-- CuantoEs Escolar / Entrega 03A
-- Requires 01 schema and 02 access v2. Execute the entire file.
-- No public tables are modified. The escolar schema remains unexposed.
BEGIN;

-- An idempotency key prevents duplicate registrations on retries.
ALTER TABLE escolar.students
    ADD COLUMN IF NOT EXISTS registration_request_id uuid;
CREATE UNIQUE INDEX IF NOT EXISTS escolar_students_registration_request_uidx
    ON escolar.students (business_id, registration_request_id)
    WHERE registration_request_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS escolar_contracts_student_period_idx
    ON escolar.contracts (business_id, student_id, starts_on DESC);
CREATE INDEX IF NOT EXISTS escolar_customers_business_whatsapp_idx
    ON escolar.customers (business_id, whatsapp);

-- All writes are contained in this RPC. No direct table write grants.
-- Definer privileges are restricted by an explicit membership check.
CREATE OR REPLACE FUNCTION public.cuantoes_escolar_create_student(
    p_business_id uuid,
    p_student_name text,
    p_school text,
    p_customer_name text,
    p_whatsapp text,
    p_monthly_fee bigint,
    p_due_day integer,
    p_start_period date,
    p_end_period date,
    p_request_id uuid
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $fn$
DECLARE
    v_actor uuid := auth.uid();
    v_student_name text := btrim(coalesce(p_student_name, ''));
    v_school text := nullif(btrim(coalesce(p_school, '')), '');
    v_customer_name text := btrim(coalesce(p_customer_name, ''));
    v_phone text := regexp_replace(btrim(coalesce(p_whatsapp, '')), '[[:space:]()+.-]', '', 'g');
    v_student_id uuid;
    v_customer_id uuid;
    v_contract_id uuid;
    v_months integer;
BEGIN
    IF v_actor IS NULL OR p_business_id IS NULL THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Acceso no autorizado al transporte.';
    END IF;

    -- Serialize registrations per business, including retry checks and
    -- guardian reuse. A different business never shares this lock.
    PERFORM 1 FROM escolar.businesses b
    WHERE b.id = p_business_id AND b.sector = 'school_transport'
      AND EXISTS (
          SELECT 1 FROM escolar.members m
          WHERE m.business_id = b.id AND m.user_id = v_actor
            AND m.role IN ('owner', 'operator')
      )
    FOR UPDATE OF b;
    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Acceso no autorizado al transporte.';
    END IF;

    IF p_request_id IS NULL THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Identificador de registro obligatorio.';
    END IF;
    IF char_length(v_student_name) NOT BETWEEN 2 AND 120
       OR char_length(v_customer_name) NOT BETWEEN 2 AND 120
       OR coalesce(char_length(v_school), 0) > 160 THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Revisa los nombres del alumno, responsable y colegio.';
    END IF;
    -- Paraguay mobile: local, national without 0, or country code.
    IF v_phone ~ '^09[0-9]{8}$' THEN
        v_phone := '+595' || substring(v_phone FROM 2);
    ELSIF v_phone ~ '^9[0-9]{8}$' THEN
        v_phone := '+595' || v_phone;
    ELSIF v_phone ~ '^5959[0-9]{8}$' THEN
        v_phone := '+' || v_phone;
    ELSE
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Ingresa un numero de celular paraguayo valido.';
    END IF;
    IF p_monthly_fee IS NULL OR p_monthly_fee NOT BETWEEN 1 AND 100000000 THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'La mensualidad debe ser un importe positivo en guaranies.';
    END IF;
    IF p_due_day IS NULL OR p_due_day NOT BETWEEN 1 AND 28 THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'El dia de vencimiento debe estar entre 1 y 28.';
    END IF;
    IF p_start_period IS NULL OR p_end_period IS NULL
       OR NOT isfinite(p_start_period) OR NOT isfinite(p_end_period)
       OR p_start_period NOT BETWEEN DATE '2020-01-01' AND DATE '2100-12-01'
       OR p_end_period NOT BETWEEN DATE '2020-01-01' AND DATE '2100-12-01'
       OR extract(day FROM p_start_period) <> 1
       OR extract(day FROM p_end_period) <> 1
       OR p_end_period < p_start_period THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Selecciona un periodo mensual valido.';
    END IF;
    v_months := ((extract(year FROM p_end_period) - extract(year FROM p_start_period)) * 12
                 + extract(month FROM p_end_period) - extract(month FROM p_start_period) + 1)::integer;
    IF v_months NOT BETWEEN 1 AND 12 THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'El contrato debe tener entre 1 y 12 mensualidades.';
    END IF;

    -- Retrying the same registration returns its existing ID, without writes.
    SELECT s.id INTO v_student_id
    FROM escolar.students s
    WHERE s.business_id = p_business_id AND s.registration_request_id = p_request_id;
    IF FOUND THEN RETURN v_student_id; END IF;

    -- Reuse a guardian only when name and normalized mobile match in this
    -- business. A phone alone is not proof of identity or authorization.
    SELECT c.id INTO v_customer_id
    FROM escolar.customers c
    WHERE c.business_id = p_business_id AND c.whatsapp = v_phone
      AND lower(btrim(c.name)) = lower(v_customer_name)
    ORDER BY c.id LIMIT 1;
    IF NOT FOUND THEN
        INSERT INTO escolar.customers (business_id, name, whatsapp)
        VALUES (p_business_id, v_customer_name, v_phone)
        RETURNING id INTO v_customer_id;
    END IF;

    INSERT INTO escolar.students (business_id, customer_id, name, school, registration_request_id)
    VALUES (p_business_id, v_customer_id, v_student_name, v_school, p_request_id)
    RETURNING id INTO v_student_id;

    INSERT INTO escolar.contracts (business_id, student_id, starts_on, ends_on, monthly_fee, due_day)
    VALUES (p_business_id, v_student_id, p_start_period,
            (p_end_period + interval '1 month' - interval '1 day')::date,
            p_monthly_fee, p_due_day)
    RETURNING id INTO v_contract_id;

    INSERT INTO escolar.installments (business_id, contract_id, period, due_on, amount)
    SELECT p_business_id, v_contract_id, g.month_start::date,
           g.month_start::date + (p_due_day - 1), p_monthly_fee
    FROM generate_series(p_start_period::timestamp, p_end_period::timestamp, interval '1 month') AS g(month_start);

    INSERT INTO escolar.audit_log (business_id, actor_id, event, entity_id)
    VALUES (p_business_id, v_actor, 'student_created', v_student_id);
    RETURN v_student_id;
END;
$fn$;

-- Read only the list for a business the caller belongs to.
-- Explicit authorization is necessary because the function is SECURITY DEFINER.
CREATE OR REPLACE FUNCTION public.cuantoes_escolar_list_students(p_business_id uuid)
RETURNS TABLE (
    student_id uuid,
    student_name text,
    school text,
    student_active boolean,
    customer_id uuid,
    customer_name text,
    customer_whatsapp text,
    contract_id uuid,
    starts_on date,
    ends_on date,
    monthly_fee bigint,
    due_day integer,
    installment_count bigint
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $fn$
BEGIN
    IF auth.uid() IS NULL OR NOT EXISTS (
        SELECT 1 FROM escolar.members m
        JOIN escolar.businesses b ON b.id = m.business_id
        WHERE m.business_id = p_business_id AND m.user_id = auth.uid()
          AND m.role IN ('owner', 'operator') AND b.sector = 'school_transport'
    ) THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Acceso no autorizado al transporte.';
    END IF;

    RETURN QUERY
    SELECT s.id, s.name, s.school, s.active, c.id, c.name, c.whatsapp,
           k.id, k.starts_on, k.ends_on, k.monthly_fee, k.due_day,
           (SELECT count(*) FROM escolar.installments i
            WHERE i.business_id = s.business_id AND i.contract_id = k.id AND i.cancelled_at IS NULL)
    FROM escolar.students s
    JOIN escolar.customers c ON c.business_id = s.business_id AND c.id = s.customer_id
    LEFT JOIN LATERAL (
        SELECT ct.id, ct.starts_on, ct.ends_on, ct.monthly_fee, ct.due_day
        FROM escolar.contracts ct
        WHERE ct.business_id = s.business_id AND ct.student_id = s.id
        ORDER BY ct.starts_on DESC, ct.id DESC LIMIT 1
    ) k ON true
    WHERE s.business_id = p_business_id
    ORDER BY s.active DESC, lower(s.name), s.id;
END;
$fn$;

REVOKE ALL ON FUNCTION public.cuantoes_escolar_create_student(uuid,text,text,text,text,bigint,integer,date,date,uuid)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.cuantoes_escolar_list_students(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cuantoes_escolar_create_student(uuid,text,text,text,text,bigint,integer,date,date,uuid)
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.cuantoes_escolar_list_students(uuid)
    TO authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
