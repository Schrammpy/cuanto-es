-- CuantoEs Escolar / Entrega 17A. Base de referencia: bc02de4.
-- Ejecutar el archivo COMPLETO como postgres en SQL Editor.
-- Aditivo: no sustituye RPC existentes ni carga datos. No exponer escolar.
BEGIN;
SET LOCAL lock_timeout = '5s';

-- Confirmar que la logica que vamos a reutilizar coincide con la referencia.
-- Ignorar CRLF y espacios exteriores, como en Entrega 10A.
DO $preflight$
DECLARE r record; v_source text;
BEGIN
    FOR r IN SELECT * FROM (VALUES
        ('escolar.require_payment_member(uuid,boolean,boolean)','ed91bfe6a8565f977e9a1a3469167697'),
        ('public.cuantoes_escolar_record_payment(uuid,uuid,bigint,text,uuid)','99cfd8b7093095a6a4a32e18a1bc409e')
    ) AS x(signature,expected_hash) LOOP
        SELECT p.prosrc INTO v_source FROM pg_catalog.pg_proc p
        WHERE p.oid=to_regprocedure(r.signature);
        IF v_source IS NULL OR md5(btrim(replace(v_source,chr(13),''),E' \t\n')) <> r.expected_hash THEN
            RAISE EXCEPTION '17A: la funcion % no coincide con bc02de4. Detener y revisar; no se aplicaron cambios.',r.signature;
        END IF;
    END LOOP;
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_attribute
        WHERE attrelid='escolar.audit_log'::regclass AND attname='details' AND NOT attisdropped) THEN
        RAISE EXCEPTION '17A: falta audit_log.details de Entrega 07A. Detener y revisar.';
    END IF;
    IF to_regclass('escolar.payment_batches') IS NOT NULL OR
       to_regprocedure('public.cuantoes_escolar_record_payment_batch(uuid,date,text,uuid,jsonb)') IS NOT NULL THEN
        RAISE EXCEPTION '17A: ya existe un objeto de cobros multiples. No reinstalar; verificar el estado.';
    END IF;
END;
$preflight$;

-- Recibo privado e inmutable del lote, para reintentos de la operacion completa.
-- No es un segundo libro de cobros: pagos/allocations siguen siendo la verdad.
CREATE TABLE escolar.payment_batches (
    business_id uuid NOT NULL REFERENCES escolar.businesses(id),
    batch_id uuid NOT NULL,
    recorded_by uuid NOT NULL REFERENCES auth.users(id),
    period date NOT NULL CHECK (period BETWEEN DATE '2020-01-01' AND DATE '2100-12-01' AND extract(day FROM period)=1),
    method text NOT NULL CHECK (method IN ('cash','transfer','qr','other')),
    items jsonb NOT NULL CHECK (jsonb_typeof(items)='array' AND jsonb_array_length(items) BETWEEN 1 AND 20),
    payment_count integer NOT NULL CHECK (payment_count BETWEEN 1 AND 20),
    total_amount bigint NOT NULL CHECK (total_amount>0 AND total_amount<=2000000000),
    receipt jsonb NOT NULL CHECK (jsonb_typeof(receipt)='array'),
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (business_id,batch_id),
    CHECK (jsonb_array_length(items)=payment_count AND jsonb_array_length(receipt)=payment_count)
);
ALTER TABLE escolar.payment_batches ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON escolar.payment_batches FROM PUBLIC,anon,authenticated,service_role;

-- p_items = [{"installment_id":"uuid","expected_pending":150000}, ...]
-- expected_pending is the exact displayed/confirmed balance, not an instruction
-- to calculate and silently charge an updated balance. One period/method per batch.
-- A retry must reuse batch_id AND the complete original payload, even if order changes.
CREATE FUNCTION public.cuantoes_escolar_record_payment_batch(
    p_business_id uuid,p_period date,p_method text,p_batch_id uuid,p_items jsonb
)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = ''
AS $fn$
DECLARE
    v_actor uuid;
    v_item jsonb;
    v_quota uuid;
    v_amount bigint;
    v_number numeric;
    v_count integer;
    v_expected bigint;
    v_applied bigint;
    v_total bigint := 0;
    v_items jsonb := '[]'::jsonb;
    v_receipt jsonb := '[]'::jsonb;
    v_existing escolar.payment_batches%ROWTYPE;
    v_request uuid;
    v_payment uuid;
    v_voided integer;
BEGIN
    -- Read committed is the existing PostgREST transaction model. Do not use
    -- an old repeatable-read snapshot after waiting on the business lock.
    IF current_setting('transaction_isolation') <> 'read committed' THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='El registro de lotes requiere una transaccion READ COMMITTED.';
    END IF;
    -- Serialize with all existing Escolar writers for the same business.
    v_actor := escolar.require_payment_member(p_business_id,true,false);
    IF p_batch_id IS NULL OR p_period IS NULL OR NOT isfinite(p_period)
       OR p_period NOT BETWEEN DATE '2020-01-01' AND DATE '2100-12-01'
       OR extract(day FROM p_period)<>1 OR p_method IS NULL
       OR p_method NOT IN ('cash','transfer','qr','other') THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Revisa el mes, el medio de pago y el identificador del lote.';
    END IF;
    IF jsonb_typeof(p_items) IS DISTINCT FROM 'array' THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Selecciona entre 1 y 20 cuotas.';
    END IF;
    v_count := jsonb_array_length(p_items);
    IF v_count NOT BETWEEN 1 AND 20 OR octet_length(p_items::text)>8192 THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Selecciona entre 1 y 20 cuotas validas por lote.';
    END IF;

    -- Validate shapes and amounts explicitly before casting. Reject repeated IDs.
    FOR v_item IN SELECT e.value FROM jsonb_array_elements(p_items) AS e(value) LOOP
        IF jsonb_typeof(v_item) IS DISTINCT FROM 'object' THEN
            RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='La seleccion contiene una cuota invalida.';
        END IF;
        IF jsonb_typeof(v_item->'installment_id') IS DISTINCT FROM 'string'
           OR (v_item->>'installment_id') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
           OR jsonb_typeof(v_item->'expected_pending') IS DISTINCT FROM 'number'
           OR (v_item - 'installment_id' - 'expected_pending') <> '{}'::jsonb THEN
            RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='La seleccion contiene una cuota o importe invalido.';
        END IF;
        v_quota := (v_item->>'installment_id')::uuid;
        v_number := (v_item->>'expected_pending')::numeric;
        IF v_number NOT BETWEEN 1 AND 100000000 OR v_number<>trunc(v_number) THEN
            RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='El saldo confirmado debe ser un importe entero positivo en guaranies.';
        END IF;
        v_amount := v_number::bigint;
        IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_items) AS e(value)
                   WHERE (e.value->>'installment_id')::uuid=v_quota) THEN
            RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Hay una cuota repetida en la seleccion.';
        END IF;
        v_items := v_items || jsonb_build_array(jsonb_build_object('installment_id',v_quota,'expected_pending',v_amount));
        v_total := v_total+v_amount;
    END LOOP;
    SELECT jsonb_agg(e.value ORDER BY (e.value->>'installment_id')::uuid)
    INTO v_items FROM jsonb_array_elements(v_items) AS e(value);

    -- Read a committed receipt BEFORE checking balances. Same actor+payload only.
    SELECT b.* INTO v_existing FROM escolar.payment_batches b
    WHERE b.business_id=p_business_id AND b.batch_id=p_batch_id;
    IF FOUND THEN
        IF v_existing.recorded_by IS DISTINCT FROM v_actor OR v_existing.period IS DISTINCT FROM p_period
           OR v_existing.method IS DISTINCT FROM p_method OR v_existing.items IS DISTINCT FROM v_items THEN
            RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='El identificador del lote ya fue utilizado con otros datos.';
        END IF;
        SELECT count(*)::integer INTO v_voided FROM escolar.payments p
        JOIN jsonb_array_elements(v_existing.receipt) AS e(value) ON p.id=(e.value->>'payment_id')::uuid
        WHERE p.business_id=p_business_id AND p.voided_at IS NOT NULL;
        RETURN jsonb_build_object('batch_id',p_batch_id,'period',p_period,'method',p_method,
            'payment_count',v_existing.payment_count,'total_amount',v_existing.total_amount,
            'payments',v_existing.receipt,'replayed',true,'voided_count',v_voided);
    END IF;

    -- Check every installment and its confirmed balance before creating ANY payment.
    -- Do not restrict to active students: an inactive student can owe historical dues.
    -- Only non-cancelled installments of the authorized business and selected month.
    FOR v_item IN SELECT e.value FROM jsonb_array_elements(v_items) AS e(value) LOOP
        v_quota := (v_item->>'installment_id')::uuid;
        v_amount := (v_item->>'expected_pending')::bigint;
        SELECT i.amount INTO v_expected FROM escolar.installments i
        WHERE i.business_id=p_business_id AND i.id=v_quota AND i.period=p_period AND i.cancelled_at IS NULL
        FOR UPDATE OF i;
        IF NOT FOUND THEN
            RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Una cuota no esta disponible para este transporte y mes. Actualiza la lista. No se registro el lote.';
        END IF;
        SELECT coalesce(sum(a.amount),0)::bigint INTO v_applied
        FROM escolar.allocations a JOIN escolar.payments p ON p.business_id=a.business_id AND p.id=a.payment_id
        WHERE a.business_id=p_business_id AND a.installment_id=v_quota AND p.voided_at IS NULL;
        IF v_expected-v_applied IS DISTINCT FROM v_amount THEN
            RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Cambio el saldo de una cuota. Actualiza la lista y confirma nuevamente. No se registro el lote.';
        END IF;
    END LOOP;

    -- Every installment creates its own existing payment, allocation and audit event.
    -- No exceptions swallowed: any failure rolls the entire RPC back.
    FOR v_item IN SELECT e.value FROM jsonb_array_elements(v_items) AS e(value) LOOP
        v_quota := (v_item->>'installment_id')::uuid;
        v_amount := (v_item->>'expected_pending')::bigint;
        LOOP
            v_request := gen_random_uuid();
            EXIT WHEN NOT EXISTS (SELECT 1 FROM escolar.payments p WHERE p.business_id=p_business_id AND p.request_id=v_request);
        END LOOP;
        v_payment := public.cuantoes_escolar_record_payment(p_business_id,v_quota,v_amount,p_method,v_request);
        v_receipt := v_receipt || jsonb_build_array(jsonb_build_object('installment_id',v_quota,'payment_id',v_payment,'amount',v_amount));
    END LOOP;
    INSERT INTO escolar.payment_batches(business_id,batch_id,recorded_by,period,method,items,payment_count,total_amount,receipt)
    VALUES(p_business_id,p_batch_id,v_actor,p_period,p_method,v_items,v_count,v_total,v_receipt);
    INSERT INTO escolar.audit_log(business_id,actor_id,event,entity_id,details)
    VALUES(p_business_id,v_actor,'payment_batch_recorded',p_batch_id,
        jsonb_build_object('period',p_period,'method',p_method,'payment_count',v_count,'total_amount',v_total));
    RETURN jsonb_build_object('batch_id',p_batch_id,'period',p_period,'method',p_method,
        'payment_count',v_count,'total_amount',v_total,'payments',v_receipt,'replayed',false,'voided_count',0);
END;
$fn$;
REVOKE ALL ON FUNCTION public.cuantoes_escolar_record_payment_batch(uuid,date,text,uuid,jsonb) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.cuantoes_escolar_record_payment_batch(uuid,date,text,uuid,jsonb) TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
