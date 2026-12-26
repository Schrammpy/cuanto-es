-- CuantoEs Escolar / 07A. Requires migrations 01 through 06A.
-- Run entire file in Supabase SQL Editor as postgres. No existing public tables changed.
BEGIN;

-- Store non-secret change metadata; existing events remain valid.
ALTER TABLE escolar.audit_log ADD COLUMN IF NOT EXISTS details jsonb;

-- Edit the student's profile without modifying a shared guardian record.
-- A different name/phone is a different association and requires confirmation.
CREATE OR REPLACE FUNCTION public.cuantoes_escolar_update_student(
    p_business_id uuid, p_student_id uuid, p_student_name text, p_school text,
    p_customer_name text, p_whatsapp text, p_confirm_guardian_change boolean DEFAULT false
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $fn$
DECLARE
    v_actor uuid;
    v_old escolar.students%ROWTYPE;
    v_guardian escolar.customers%ROWTYPE;
    v_name text := btrim(coalesce(p_student_name,''));
    v_school text := nullif(btrim(coalesce(p_school,'')),'');
    v_customer_name text := btrim(coalesce(p_customer_name,''));
    v_phone text := regexp_replace(btrim(coalesce(p_whatsapp,'')), '[[:space:]()+.-]', '', 'g');
    v_customer_id uuid;
    v_changed boolean;
    v_revoked integer := 0;
BEGIN
    v_actor := escolar.require_payment_member(p_business_id,true,false);
    SELECT s.* INTO v_old FROM escolar.students s
    WHERE s.business_id=p_business_id AND s.id=p_student_id FOR UPDATE OF s;
    IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Alumno no disponible.'; END IF;
    SELECT c.* INTO STRICT v_guardian FROM escolar.customers c
    WHERE c.business_id=p_business_id AND c.id=v_old.customer_id;
    IF char_length(v_name) NOT BETWEEN 2 AND 120 OR char_length(v_customer_name) NOT BETWEEN 2 AND 120
       OR coalesce(char_length(v_school),0)>160 THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Revisa los nombres y el colegio.';
    END IF;
    IF v_phone ~ '^09[0-9]{8}$' THEN v_phone := '+595'||substring(v_phone FROM 2);
    ELSIF v_phone ~ '^9[0-9]{8}$' THEN v_phone := '+595'||v_phone;
    ELSIF v_phone ~ '^5959[0-9]{8}$' THEN v_phone := '+'||v_phone;
    ELSE RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Ingresa un celular paraguayo valido.';
    END IF;
    v_changed := v_customer_name IS DISTINCT FROM v_guardian.name OR v_phone IS DISTINCT FROM v_guardian.whatsapp;
    v_customer_id := v_old.customer_id;
    IF v_changed THEN
        IF p_confirm_guardian_change IS DISTINCT FROM true THEN
            RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Confirma el cambio de responsable. Se revocaran sus accesos anteriores para este alumno.';
        END IF;
        SELECT c.id INTO v_customer_id FROM escolar.customers c
        WHERE c.business_id=p_business_id AND c.whatsapp=v_phone AND c.name=v_customer_name
        ORDER BY c.id LIMIT 1;
        IF NOT FOUND THEN
            INSERT INTO escolar.customers(business_id,name,whatsapp)
            VALUES(p_business_id,v_customer_name,v_phone) RETURNING id INTO v_customer_id;
        END IF;
        -- Keep other students of the same guardian and all historical requests intact.
        UPDATE escolar.parent_access a SET revoked_at=now()
        WHERE a.business_id=p_business_id AND a.student_id=p_student_id AND a.revoked_at IS NULL;
        GET DIAGNOSTICS v_revoked=ROW_COUNT;
    END IF;
    IF v_name IS DISTINCT FROM v_old.name OR v_school IS DISTINCT FROM v_old.school OR v_changed THEN
        UPDATE escolar.students s SET name=v_name,school=v_school,customer_id=v_customer_id
        WHERE s.business_id=p_business_id AND s.id=p_student_id;
        INSERT INTO escolar.audit_log(business_id,actor_id,event,entity_id,details)
        VALUES(p_business_id,v_actor,'student_updated',p_student_id,
            jsonb_build_object('name_changed',v_name IS DISTINCT FROM v_old.name,
                'school_changed',v_school IS DISTINCT FROM v_old.school,
                'old_customer_id',v_old.customer_id,'new_customer_id',v_customer_id,'revoked_accesses',v_revoked));
    END IF;
    RETURN jsonb_build_object('student_id',p_student_id,'customer_id',v_customer_id,
        'guardian_changed',v_changed,'revoked_accesses',v_revoked);
END;
$fn$;

-- Annual student card for staff. Includes cancelled installments and balances.
-- The amount in each installment is authoritative, not the current contract fee.
CREATE OR REPLACE FUNCTION public.cuantoes_escolar_student_installments(
    p_business_id uuid,p_student_id uuid,p_year integer
)
RETURNS TABLE (installment_id uuid,contract_id uuid,period date,due_on date,
    expected_amount bigint,applied_amount bigint,pending_amount bigint,payment_status text,
    payment_count bigint,pending_review boolean,cancelled_at timestamptz)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $fn$
BEGIN
    PERFORM escolar.require_payment_member(p_business_id,false,false);
    IF p_year IS NULL OR p_year NOT BETWEEN 2020 AND 2100 THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Selecciona un anio valido.';
    END IF;
    IF NOT EXISTS(SELECT 1 FROM escolar.students s WHERE s.business_id=p_business_id AND s.id=p_student_id) THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Alumno no disponible.';
    END IF;
    RETURN QUERY
    SELECT i.id,i.contract_id,i.period,i.due_on,i.amount,a.applied,
        CASE WHEN i.cancelled_at IS NOT NULL THEN 0::bigint ELSE greatest(i.amount-a.applied,0) END,
        CASE WHEN i.cancelled_at IS NOT NULL THEN 'cancelled'
            WHEN a.applied>=i.amount THEN 'paid' WHEN a.applied>0 THEN 'partial'
            WHEN i.due_on < (now() AT TIME ZONE 'America/Asuncion')::date THEN 'overdue' ELSE 'pending' END,
        a.n,EXISTS(SELECT 1 FROM escolar.review_requests r WHERE r.business_id=i.business_id
            AND r.installment_id=i.id AND r.status='pending'),i.cancelled_at
    FROM escolar.contracts k JOIN escolar.installments i ON i.business_id=k.business_id AND i.contract_id=k.id
    CROSS JOIN LATERAL (
        SELECT coalesce(sum(al.amount) FILTER (WHERE p.voided_at IS NULL),0)::bigint AS applied,count(*) AS n
        FROM escolar.allocations al JOIN escolar.payments p ON p.business_id=al.business_id AND p.id=al.payment_id
        WHERE al.business_id=i.business_id AND al.installment_id=i.id
    ) a
    WHERE k.business_id=p_business_id AND k.student_id=p_student_id
        AND i.period>=make_date(p_year,1,1) AND i.period<make_date(p_year+1,1,1)
    ORDER BY i.period,i.id;
END;
$fn$;

-- Only future months, starting from a selected month. Skip any installment
-- with payment history (including voided payments) or an unresolved review.
-- Owner only. Keep original periods/amounts in the audit trail.
CREATE OR REPLACE FUNCTION public.cuantoes_escolar_adjust_future_installments(
    p_business_id uuid,p_student_id uuid,p_contract_id uuid,p_from_period date,
    p_monthly_fee bigint,p_due_day integer
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $fn$
DECLARE
    v_actor uuid;
    v_contract escolar.contracts%ROWTYPE;
    v_current date := date_trunc('month',now() AT TIME ZONE 'America/Asuncion')::date;
    v_changed integer := 0;
    v_eligible integer := 0;
    v_skipped integer := 0;
    v_details jsonb := '[]'::jsonb;
    v_row record;
BEGIN
    v_actor := escolar.require_payment_member(p_business_id,true,true);
    IF p_from_period IS NULL OR NOT isfinite(p_from_period) OR extract(day FROM p_from_period)<>1
       OR p_from_period<=v_current OR p_from_period>DATE '2100-12-01'
       OR p_monthly_fee IS NULL OR p_monthly_fee NOT BETWEEN 1 AND 100000000
       OR p_due_day IS NULL OR p_due_day NOT BETWEEN 1 AND 28 THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Selecciona un mes futuro, importe y vencimiento validos.';
    END IF;
    SELECT k.* INTO v_contract FROM escolar.contracts k JOIN escolar.students s
        ON s.business_id=k.business_id AND s.id=k.student_id
    WHERE k.business_id=p_business_id AND k.student_id=p_student_id AND k.id=p_contract_id AND s.active
    FOR UPDATE OF k;
    IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Contrato activo no disponible.'; END IF;
    IF p_from_period < date_trunc('month',v_contract.starts_on::timestamp)::date OR p_from_period>v_contract.ends_on THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='El mes debe pertenecer al contrato.';
    END IF;
    FOR v_row IN SELECT i.id,i.period,i.amount,i.due_on,
        EXISTS(SELECT 1 FROM escolar.allocations a WHERE a.business_id=i.business_id AND a.installment_id=i.id)
        OR EXISTS(SELECT 1 FROM escolar.review_requests r WHERE r.business_id=i.business_id AND r.installment_id=i.id AND r.status='pending') AS protected
        FROM escolar.installments i WHERE i.business_id=p_business_id AND i.contract_id=p_contract_id
          AND i.period>=p_from_period AND i.cancelled_at IS NULL ORDER BY i.period,i.id
    LOOP
        IF v_row.protected THEN v_skipped:=v_skipped+1; CONTINUE; END IF;
        v_eligible:=v_eligible+1;
        IF v_row.amount=p_monthly_fee AND v_row.due_on=v_row.period+(p_due_day-1) THEN CONTINUE; END IF;
        UPDATE escolar.installments i SET amount=p_monthly_fee,due_on=v_row.period+(p_due_day-1)
        WHERE i.business_id=p_business_id AND i.id=v_row.id;
        v_changed:=v_changed+1;
        v_details:=v_details||jsonb_build_array(jsonb_build_object('installment_id',v_row.id,
            'period',v_row.period,'old_amount',v_row.amount,'old_due_on',v_row.due_on));
    END LOOP;
    IF v_eligible=0 THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='No hay cuotas futuras sin movimientos ni solicitudes pendientes para modificar.';
    END IF;
    IF v_changed>0 THEN
        -- This is the reference fee; historical installment amounts stay unchanged.
        UPDATE escolar.contracts k SET monthly_fee=p_monthly_fee,due_day=p_due_day
        WHERE k.business_id=p_business_id AND k.id=p_contract_id;
        INSERT INTO escolar.audit_log(business_id,actor_id,event,entity_id,details)
        VALUES(p_business_id,v_actor,'student_future_installments_adjusted',p_student_id,
            jsonb_build_object('contract_id',p_contract_id,'from_period',p_from_period,
                'old_reference_fee',v_contract.monthly_fee,'new_fee',p_monthly_fee,'new_due_day',p_due_day,
                'skipped',v_skipped,'changes',v_details));
    END IF;
    RETURN jsonb_build_object('updated',v_changed,'unchanged',v_eligible-v_changed,'skipped',v_skipped);
END;
$fn$;

-- Mark the student inactive now. Cancel only months from the selected future
-- period. Past/current obligations and previous payments are never deleted.
-- Block the entire operation if any target month has a live payment or open review.
CREATE OR REPLACE FUNCTION public.cuantoes_escolar_deactivate_student(
    p_business_id uuid,p_student_id uuid,p_from_period date,p_reason text
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $fn$
DECLARE
    v_actor uuid;
    v_active boolean;
    v_current date := date_trunc('month',now() AT TIME ZONE 'America/Asuncion')::date;
    v_reason text := btrim(coalesce(p_reason,''));
    v_cancelled integer;
    v_ids jsonb;
BEGIN
    v_actor := escolar.require_payment_member(p_business_id,true,true);
    IF p_from_period IS NULL OR NOT isfinite(p_from_period) OR extract(day FROM p_from_period)<>1
       OR p_from_period<=v_current OR p_from_period>DATE '2100-12-01'
       OR char_length(v_reason) NOT BETWEEN 3 AND 200 THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Selecciona el primer mes futuro a cancelar y un motivo de 3 a 200 caracteres.';
    END IF;
    SELECT s.active INTO v_active FROM escolar.students s
    WHERE s.business_id=p_business_id AND s.id=p_student_id FOR UPDATE OF s;
    IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Alumno no disponible.'; END IF;
    IF NOT v_active THEN RETURN jsonb_build_object('cancelled',0,'already_inactive',true); END IF;
    IF EXISTS(SELECT 1 FROM escolar.installments i JOIN escolar.contracts k
        ON k.business_id=i.business_id AND k.id=i.contract_id
        WHERE k.business_id=p_business_id AND k.student_id=p_student_id AND i.period>=p_from_period
          AND i.cancelled_at IS NULL AND (
            EXISTS(SELECT 1 FROM escolar.allocations a JOIN escolar.payments p
                ON p.business_id=a.business_id AND p.id=a.payment_id
                WHERE a.business_id=i.business_id AND a.installment_id=i.id AND p.voided_at IS NULL)
            OR EXISTS(SELECT 1 FROM escolar.review_requests r WHERE r.business_id=i.business_id
                AND r.installment_id=i.id AND r.status='pending')
          )) THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Hay pagos registrados o solicitudes pendientes en las cuotas a cancelar. Verifica esos movimientos antes de dar de baja.';
    END IF;
    WITH changed AS (
        UPDATE escolar.installments i SET cancelled_at=now()
        FROM escolar.contracts k WHERE k.business_id=i.business_id AND k.id=i.contract_id
          AND k.business_id=p_business_id AND k.student_id=p_student_id AND i.period>=p_from_period
          AND i.cancelled_at IS NULL RETURNING i.id,i.period,i.amount
    ) SELECT count(*)::integer,coalesce(jsonb_agg(jsonb_build_object('installment_id',c.id,'period',c.period,'amount',c.amount) ORDER BY c.period,c.id),'[]'::jsonb)
      INTO v_cancelled,v_ids FROM changed c;
    UPDATE escolar.students s SET active=false WHERE s.business_id=p_business_id AND s.id=p_student_id;
    INSERT INTO escolar.audit_log(business_id,actor_id,event,entity_id,details)
    VALUES(p_business_id,v_actor,'student_deactivated',p_student_id,
        jsonb_build_object('from_period',p_from_period,'reason',v_reason,'cancelled_installments',v_ids));
    RETURN jsonb_build_object('cancelled',v_cancelled,'already_inactive',false);
END;
$fn$;

REVOKE ALL ON FUNCTION public.cuantoes_escolar_update_student(uuid,uuid,text,text,text,text,boolean) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.cuantoes_escolar_student_installments(uuid,uuid,integer) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.cuantoes_escolar_adjust_future_installments(uuid,uuid,uuid,date,bigint,integer) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.cuantoes_escolar_deactivate_student(uuid,uuid,date,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.cuantoes_escolar_update_student(uuid,uuid,text,text,text,text,boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cuantoes_escolar_student_installments(uuid,uuid,integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cuantoes_escolar_adjust_future_installments(uuid,uuid,uuid,date,bigint,integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cuantoes_escolar_deactivate_student(uuid,uuid,date,text) TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
