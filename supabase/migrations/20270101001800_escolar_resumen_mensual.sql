-- CuantoEs Escolar / Entrega 17C-A: datos del reporte mensual.
-- Ejecutar completo como postgres. Solo lectura; no reemplaza funciones existentes.
BEGIN;
SET LOCAL lock_timeout = '5s';

DO $preflight$
DECLARE v_source text;
BEGIN
    SELECT prosrc INTO v_source FROM pg_catalog.pg_proc
    WHERE oid=to_regprocedure('escolar.require_payment_member(uuid,boolean,boolean)');
    IF v_source IS NULL OR md5(btrim(replace(v_source,chr(13),''),E' \t\n')) <> 'ed91bfe6a8565f977e9a1a3469167697' THEN
        RAISE EXCEPTION '17C-A: autorizacion distinta de bc02de4. Detener y revisar.';
    END IF;
    IF to_regprocedure('public.cuantoes_escolar_monthly_report(uuid,date)') IS NOT NULL THEN
        RAISE EXCEPTION '17C-A: la RPC ya existe. No reinstalar.';
    END IF;
    IF to_regprocedure('public.cuantoes_escolar_record_payment_batch(uuid,date,text,uuid,jsonb)') IS NULL THEN
        RAISE EXCEPTION '17C-A: falta Entrega 17A.';
    END IF;
END;
$preflight$;

-- One JSON document, one MVCC statement snapshot. No PostgREST row pagination.
-- Period balances are CURRENT at generation, not frozen at month end.
-- received_at is registration time; voided_at is reversal time.
CREATE FUNCTION public.cuantoes_escolar_monthly_report(p_business_id uuid,p_period date)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $fn$
DECLARE
    v_now timestamptz := statement_timestamp();
    v_today date := (v_now AT TIME ZONE 'America/Asuncion')::date;
    v_start timestamptz;
    v_end timestamptz;
    v_result jsonb;
    v_invalid boolean;
BEGIN
    PERFORM escolar.require_payment_member(p_business_id,false,false);
    IF p_period IS NULL OR NOT isfinite(p_period) OR extract(day FROM p_period)<>1
       OR p_period NOT BETWEEN DATE '2020-01-01' AND DATE '2100-12-01' THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Selecciona un mes valido.';
    END IF;
    v_start := p_period::timestamp AT TIME ZONE 'America/Asuncion';
    v_end := (p_period + interval '1 month') AT TIME ZONE 'America/Asuncion';

    WITH quota_base AS (
        SELECT i.id,s.id AS student_id,s.name AS student_name,i.due_on,i.amount,
               i.cancelled_at, a.applied,
               (SELECT count(*) FROM escolar.review_requests r
                 WHERE r.business_id=i.business_id AND r.installment_id=i.id AND r.status='pending') AS pending_reviews
        FROM escolar.installments i
        JOIN escolar.contracts c ON c.business_id=i.business_id AND c.id=i.contract_id
        JOIN escolar.students s ON s.business_id=c.business_id AND s.id=c.student_id
        CROSS JOIN LATERAL (
            SELECT coalesce(sum(a.amount),0) AS applied
            FROM escolar.allocations a
            JOIN escolar.payments p ON p.business_id=a.business_id AND p.id=a.payment_id
            WHERE a.business_id=i.business_id AND a.installment_id=i.id AND p.voided_at IS NULL
        ) a
        WHERE i.business_id=p_business_id AND i.period=p_period
    ), quota_rows AS (
        SELECT q.*,
            CASE WHEN q.cancelled_at IS NOT NULL THEN 0 ELSE q.amount-q.applied END AS pending,
            CASE WHEN q.cancelled_at IS NOT NULL THEN 'cancelled'
                 WHEN q.applied=q.amount THEN 'paid' WHEN q.applied>0 THEN 'partial' ELSE 'unpaid' END AS status
        FROM quota_base q
    ), quota_summary AS (
        SELECT count(*) AS quota_count,
            count(DISTINCT student_id) FILTER (WHERE cancelled_at IS NULL) AS students_with_dues,
            count(*) FILTER (WHERE status='paid') AS paid_count,
            count(*) FILTER (WHERE status='partial') AS partial_count,
            count(*) FILTER (WHERE status='unpaid') AS unpaid_count,
            count(*) FILTER (WHERE status='cancelled') AS cancelled_count,
            count(*) FILTER (WHERE cancelled_at IS NULL AND pending>0 AND due_on<v_today) AS overdue_count,
            coalesce(sum(amount) FILTER (WHERE cancelled_at IS NULL),0) AS expected_amount,
            coalesce(sum(applied) FILTER (WHERE cancelled_at IS NULL),0) AS applied_amount,
            coalesce(sum(pending),0) AS pending_amount,
            coalesce(sum(pending) FILTER (WHERE due_on<v_today),0) AS overdue_amount,
            coalesce(sum(pending) FILTER (WHERE due_on>=v_today),0) AS not_overdue_amount,
            coalesce(sum(amount) FILTER (WHERE cancelled_at IS NOT NULL),0) AS cancelled_nominal_amount,
            coalesce(sum(pending_reviews),0) AS pending_review_count,
            coalesce(bool_or(applied>amount OR (cancelled_at IS NOT NULL AND applied<>0)),false) AS inconsistent
        FROM quota_rows
    ), payment_scope AS (
        -- Union by payment ID so a payment contributes to totals only once,
        -- even if in all three scopes or allocated across multiple installments.
        SELECT p.id FROM escolar.payments p
        WHERE p.business_id=p_business_id AND p.received_at>=v_start AND p.received_at<v_end
        UNION
        SELECT p.id FROM escolar.payments p
        WHERE p.business_id=p_business_id AND p.voided_at>=v_start AND p.voided_at<v_end
        UNION
        SELECT a.payment_id FROM escolar.allocations a
        JOIN escolar.installments i ON i.business_id=a.business_id AND i.id=a.installment_id
        WHERE a.business_id=p_business_id AND i.period=p_period
    ), payment_rows AS (
        SELECT p.id,p.amount,p.method,p.received_at,p.voided_at,
            (p.received_at>=v_start AND p.received_at<v_end) AS registered_in_period,
            coalesce(p.voided_at>=v_start AND p.voided_at<v_end,false) AS voided_in_period,
            a.applies_to_period,a.allocations,a.allocated_amount
        FROM payment_scope x
        JOIN escolar.payments p ON p.business_id=p_business_id AND p.id=x.id
        CROSS JOIN LATERAL (
            SELECT coalesce(bool_or(i.period=p_period),false) AS applies_to_period,
                coalesce(sum(al.amount),0) AS allocated_amount,
                coalesce(jsonb_agg(jsonb_build_object(
                    'student_name',s.name,'period',i.period,'amount',al.amount
                ) ORDER BY i.period,lower(s.name),i.id),'[]'::jsonb) AS allocations
            FROM escolar.allocations al
            JOIN escolar.installments i ON i.business_id=al.business_id AND i.id=al.installment_id
            JOIN escolar.contracts c ON c.business_id=i.business_id AND c.id=i.contract_id
            JOIN escolar.students s ON s.business_id=c.business_id AND s.id=c.student_id
            WHERE al.business_id=p.business_id AND al.payment_id=p.id
        ) a
    ), movement_summary AS (
        SELECT count(*) FILTER (WHERE registered_in_period) AS registered_count,
            count(*) FILTER (WHERE registered_in_period AND voided_at IS NULL) AS registered_valid_count,
            coalesce(sum(amount) FILTER (WHERE registered_in_period),0) AS registered_gross_amount,
            coalesce(sum(amount) FILTER (WHERE registered_in_period AND voided_at IS NOT NULL),0) AS registered_voided_amount,
            coalesce(sum(amount) FILTER (WHERE registered_in_period AND voided_at IS NULL),0) AS registered_valid_amount,
            count(*) FILTER (WHERE voided_in_period) AS voided_in_period_count,
            coalesce(sum(amount) FILTER (WHERE voided_in_period),0) AS voided_in_period_amount,
            count(*) FILTER (WHERE applies_to_period AND voided_at IS NOT NULL) AS linked_voided_count,
            coalesce(bool_or(allocated_amount<>amount),false) AS inconsistent
        FROM payment_rows
    ), methods AS (
        SELECT x.method,
            count(p.id) AS registered_count,
            coalesce(sum(p.amount),0) AS gross_amount,
            coalesce(sum(p.amount) FILTER (WHERE p.voided_at IS NOT NULL),0) AS voided_amount,
            coalesce(sum(p.amount) FILTER (WHERE p.voided_at IS NULL),0) AS valid_amount
        FROM (VALUES ('cash'),('transfer'),('qr'),('other')) x(method)
        LEFT JOIN payment_rows p ON p.method=x.method AND p.registered_in_period
        GROUP BY x.method
    )
    SELECT jsonb_build_object(
        'version',1,'business_name',b.name,'period',p_period,'generated_at',v_now,'as_of_date',v_today,
        'timezone','America/Asuncion',
        'quota_summary',to_jsonb(qs)-'inconsistent',
        'movement_summary',to_jsonb(ms)-'inconsistent',
        'methods',(SELECT jsonb_agg(to_jsonb(m) ORDER BY m.method) FROM methods m),
        'installments',(SELECT coalesce(jsonb_agg(jsonb_build_object(
            'student_name',q.student_name,'due_on',q.due_on,'nominal_amount',q.amount,
            'expected_amount',CASE WHEN q.cancelled_at IS NOT NULL THEN 0 ELSE q.amount END,
            'applied_amount',q.applied,'pending_amount',q.pending,'status',q.status,
            'overdue',q.cancelled_at IS NULL AND q.pending>0 AND q.due_on<v_today,
            'pending_reviews',q.pending_reviews
        ) ORDER BY lower(q.student_name),q.student_id,q.id),'[]'::jsonb) FROM quota_rows q),
        'payments',(SELECT coalesce(jsonb_agg(jsonb_build_object(
            'amount',p.amount,'method',p.method,'received_at',p.received_at,'voided_at',p.voided_at,
            'registered_in_period',p.registered_in_period,'voided_in_period',p.voided_in_period,
            'applies_to_period',p.applies_to_period,'allocations',p.allocations
        ) ORDER BY p.received_at,p.id),'[]'::jsonb) FROM payment_rows p)
    ), qs.inconsistent OR ms.inconsistent
    INTO v_result,v_invalid
    FROM escolar.businesses b CROSS JOIN quota_summary qs CROSS JOIN movement_summary ms
    WHERE b.id=p_business_id AND b.sector='school_transport';

    IF v_result IS NULL THEN
        RAISE EXCEPTION USING ERRCODE='42501', MESSAGE='Acceso no autorizado al transporte.';
    END IF;
    IF v_invalid THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Se detectaron importes inconsistentes. Revisa los movimientos antes de generar el resumen.';
    END IF;
    RETURN v_result;
END;
$fn$;

REVOKE ALL ON FUNCTION public.cuantoes_escolar_monthly_report(uuid,date) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.cuantoes_escolar_monthly_report(uuid,date) TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
