-- CuantoEs Escolar - Entrega 04A: cobros y anulaciones.
-- Requiere las entregas 01, 02 (v2) y 03A. Ejecutar el archivo completo.
-- Sin cambios en tablas public, sin exponer escolar ni dar permisos de escritura directa.
BEGIN;

-- Internal authorization helper: all operations require an assigned business.
-- Writers lock the business row, consistently with create_student (03A).
CREATE OR REPLACE FUNCTION escolar.require_payment_member(
    p_business_id uuid, p_write boolean, p_owner_only boolean
)
RETURNS uuid
LANGUAGE plpgsql SECURITY INVOKER SET search_path = ''
AS $fn$
DECLARE
    v_actor uuid := auth.uid();
BEGIN
    IF v_actor IS NULL OR p_business_id IS NULL THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Acceso no autorizado al transporte.';
    END IF;
    IF p_write THEN
        PERFORM 1 FROM escolar.businesses b
        WHERE b.id = p_business_id AND b.sector = 'school_transport'
          AND EXISTS (SELECT 1 FROM escolar.members m WHERE m.business_id = b.id
              AND m.user_id = v_actor AND (m.role = 'owner' OR (NOT p_owner_only AND m.role = 'operator')))
        FOR UPDATE OF b;
        IF NOT FOUND THEN
            RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Acceso no autorizado al transporte.';
        END IF;
    ELSE
        IF NOT EXISTS (SELECT 1 FROM escolar.businesses b JOIN escolar.members m ON m.business_id = b.id
            WHERE b.id = p_business_id AND b.sector = 'school_transport' AND m.user_id = v_actor
              AND (m.role = 'owner' OR (NOT p_owner_only AND m.role = 'operator'))) THEN
            RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Acceso no autorizado al transporte.';
        END IF;
    END IF;
    RETURN v_actor;
END;
$fn$;
REVOKE ALL ON FUNCTION escolar.require_payment_member(uuid,boolean,boolean) FROM PUBLIC, anon, authenticated, service_role;

-- List all non-cancelled installments for a selected month.
CREATE OR REPLACE FUNCTION public.cuantoes_escolar_list_installments(p_business_id uuid, p_period date)
RETURNS TABLE (
    installment_id uuid, student_id uuid, student_name text,
    customer_name text, customer_whatsapp text, period date, due_on date,
    expected_amount bigint, applied_amount bigint, pending_amount bigint,
    payment_status text
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $fn$
BEGIN
    PERFORM escolar.require_payment_member(p_business_id, false, false);
    IF p_period IS NULL OR NOT isfinite(p_period) OR extract(day FROM p_period) <> 1 THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Selecciona un periodo mensual valido.';
    END IF;
    RETURN QUERY
    SELECT i.id, s.id, s.name, c.name, c.whatsapp, i.period, i.due_on,
           i.amount, a.applied, greatest(i.amount - a.applied, 0),
           CASE WHEN a.applied >= i.amount THEN 'paid'
                WHEN a.applied > 0 THEN 'partial'
                WHEN i.due_on < (now() AT TIME ZONE 'America/Asuncion')::date THEN 'overdue'
                ELSE 'pending' END
    FROM escolar.installments i
    JOIN escolar.contracts k ON k.business_id = i.business_id AND k.id = i.contract_id
    JOIN escolar.students s ON s.business_id = k.business_id AND s.id = k.student_id
    JOIN escolar.customers c ON c.business_id = s.business_id AND c.id = s.customer_id
    CROSS JOIN LATERAL (
        SELECT coalesce(sum(al.amount), 0)::bigint AS applied
        FROM escolar.allocations al
        JOIN escolar.payments p ON p.business_id = al.business_id AND p.id = al.payment_id
        WHERE al.business_id = i.business_id AND al.installment_id = i.id AND p.voided_at IS NULL
    ) a
    WHERE i.business_id = p_business_id AND i.period = p_period AND i.cancelled_at IS NULL
    ORDER BY lower(s.name), s.id, i.id;
END;
$fn$;

-- Record one payment against one installment, using integer PYG amounts.
-- All writes and audit entry are atomic. Retries must use the same request ID.
CREATE OR REPLACE FUNCTION public.cuantoes_escolar_record_payment(
    p_business_id uuid, p_installment_id uuid, p_amount bigint,
    p_method text, p_request_id uuid
)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $fn$
DECLARE
    v_actor uuid;
    v_existing escolar.payments%ROWTYPE;
    v_payment_id uuid;
    v_expected bigint;
    v_applied bigint;
BEGIN
    v_actor := escolar.require_payment_member(p_business_id, true, false);
    IF p_installment_id IS NULL OR p_request_id IS NULL OR p_amount IS NULL OR p_amount <= 0
       OR p_method IS NULL OR p_method NOT IN ('cash', 'transfer', 'qr', 'other') THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Revisa el importe, la cuota y el medio de pago.';
    END IF;
    -- Check retry before checking current balance (which may already be zero).
    SELECT p.* INTO v_existing FROM escolar.payments p
    WHERE p.business_id = p_business_id AND p.request_id = p_request_id;
    IF FOUND THEN
        IF v_existing.amount IS DISTINCT FROM p_amount OR v_existing.method IS DISTINCT FROM p_method
           OR v_existing.recorded_by IS DISTINCT FROM v_actor
           OR (SELECT count(*) FROM escolar.allocations a WHERE a.business_id = p_business_id AND a.payment_id = v_existing.id) <> 1
           OR NOT EXISTS (SELECT 1 FROM escolar.allocations a WHERE a.business_id = p_business_id
               AND a.payment_id = v_existing.id AND a.installment_id = p_installment_id AND a.amount = p_amount) THEN
            RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Identificador de pago ya utilizado con otros datos.';
        END IF;
        IF v_existing.voided_at IS NOT NULL THEN
            RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Este pago fue anulado. Inicia un nuevo registro.';
        END IF;
        RETURN v_existing.id;
    END IF;
    SELECT i.amount INTO v_expected FROM escolar.installments i
    WHERE i.business_id = p_business_id AND i.id = p_installment_id AND i.cancelled_at IS NULL
    FOR UPDATE OF i;
    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'La cuota no esta disponible.';
    END IF;
    SELECT coalesce(sum(a.amount),0)::bigint INTO v_applied
    FROM escolar.allocations a JOIN escolar.payments p ON p.business_id = a.business_id AND p.id = a.payment_id
    WHERE a.business_id = p_business_id AND a.installment_id = p_installment_id AND p.voided_at IS NULL;
    IF p_amount > v_expected - v_applied THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'El importe supera el saldo pendiente de la cuota.';
    END IF;
    INSERT INTO escolar.payments (business_id, amount, method, recorded_by, request_id)
    VALUES (p_business_id, p_amount, p_method, v_actor, p_request_id) RETURNING id INTO v_payment_id;
    INSERT INTO escolar.allocations (business_id, payment_id, installment_id, amount)
    VALUES (p_business_id, v_payment_id, p_installment_id, p_amount);
    INSERT INTO escolar.audit_log (business_id, actor_id, event, entity_id)
    VALUES (p_business_id, v_actor, 'payment_recorded', v_payment_id);
    RETURN v_payment_id;
END;
$fn$;

-- Payment history associated with a particular installment month.
-- Voided payments are retained, and their allocations are not counted in balances.
CREATE OR REPLACE FUNCTION public.cuantoes_escolar_list_payments(p_business_id uuid, p_period date)
RETURNS TABLE (
    payment_id uuid, installment_id uuid, student_name text, period date,
    amount bigint, applied_amount bigint, method text, received_at timestamptz,
    voided_at timestamptz, void_reason text
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $fn$
BEGIN
    PERFORM escolar.require_payment_member(p_business_id, false, false);
    IF p_period IS NULL OR NOT isfinite(p_period) OR extract(day FROM p_period) <> 1 THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Selecciona un periodo mensual valido.';
    END IF;
    RETURN QUERY
    SELECT p.id, i.id, s.name, i.period, p.amount, a.amount, p.method, p.received_at, p.voided_at, p.void_reason
    FROM escolar.installments i
    JOIN escolar.allocations a ON a.business_id = i.business_id AND a.installment_id = i.id
    JOIN escolar.payments p ON p.business_id = a.business_id AND p.id = a.payment_id
    JOIN escolar.contracts k ON k.business_id = i.business_id AND k.id = i.contract_id
    JOIN escolar.students s ON s.business_id = k.business_id AND s.id = k.student_id
    WHERE i.business_id = p_business_id AND i.period = p_period
    ORDER BY p.received_at DESC, p.id, i.id;
END;
$fn$;

-- Owner-only reversal. Keep the original payment and audit trail; never delete.
CREATE OR REPLACE FUNCTION public.cuantoes_escolar_void_payment(
    p_business_id uuid, p_payment_id uuid, p_reason text
)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $fn$
DECLARE
    v_actor uuid;
    v_reason text := btrim(coalesce(p_reason,''));
    v_voided_at timestamptz;
    v_old_reason text;
BEGIN
    v_actor := escolar.require_payment_member(p_business_id, true, true);
    IF p_payment_id IS NULL OR char_length(v_reason) NOT BETWEEN 3 AND 200 THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Indica un motivo de anulacion de 3 a 200 caracteres.';
    END IF;
    SELECT p.voided_at, p.void_reason INTO v_voided_at, v_old_reason
    FROM escolar.payments p WHERE p.business_id = p_business_id AND p.id = p_payment_id
    FOR UPDATE OF p;
    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'El pago no esta disponible.';
    END IF;
    IF v_voided_at IS NOT NULL THEN
        IF v_old_reason IS DISTINCT FROM v_reason THEN
            RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'El pago ya fue anulado.';
        END IF;
        RETURN p_payment_id;
    END IF;
    UPDATE escolar.payments p SET voided_at = now(), voided_by = v_actor, void_reason = v_reason
    WHERE p.business_id = p_business_id AND p.id = p_payment_id;
    INSERT INTO escolar.audit_log (business_id, actor_id, event, entity_id)
    VALUES (p_business_id, v_actor, 'payment_voided', p_payment_id);
    RETURN p_payment_id;
END;
$fn$;

REVOKE ALL ON FUNCTION public.cuantoes_escolar_list_installments(uuid,date) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.cuantoes_escolar_record_payment(uuid,uuid,bigint,text,uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.cuantoes_escolar_list_payments(uuid,date) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.cuantoes_escolar_void_payment(uuid,uuid,text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cuantoes_escolar_list_installments(uuid,date) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cuantoes_escolar_record_payment(uuid,uuid,bigint,text,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cuantoes_escolar_list_payments(uuid,date) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cuantoes_escolar_void_payment(uuid,uuid,text) TO authenticated;
NOTIFY pgrst, 'reload schema';
COMMIT;
