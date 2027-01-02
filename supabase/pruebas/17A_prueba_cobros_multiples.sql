-- CuantoEs Escolar / QA 17A. Ejecutar el archivo COMPLETO como postgres.
-- Negocios y alumnos NUEVOS, nunca usar los alumnos de la Demo Comercial.
-- Dos cuentas Auth existentes se simulan exclusivamente sobre fixtures de QA.
-- Sin mensajes externos. Sin cambios de permisos ni contrasenas de esas cuentas.
-- Todos los datos se revierten al final (las secuencias pueden avanzar).
BEGIN ISOLATION LEVEL READ COMMITTED;

DO $setup$
DECLARE
    v_actor uuid; v_other_actor uuid; v_a uuid; v_b uuid; v_op uuid; v_role text;
    v_sig text := 'public.cuantoes_escolar_record_payment_batch(uuid,date,text,uuid,jsonb)';
BEGIN
    SELECT m.user_id INTO v_actor FROM escolar.members m
    JOIN escolar.businesses b ON b.id=m.business_id
    WHERE m.role='owner' AND b.name='Transporte Escolar Mi Primer Viaje - DEMO'
    ORDER BY m.user_id LIMIT 1;
    IF v_actor IS NULL THEN RAISE EXCEPTION 'FALLO QA: falta owner de Demo Comercial 16A.'; END IF;
    SELECT m.user_id INTO v_other_actor FROM escolar.members m
    WHERE m.role='owner' AND m.user_id<>v_actor ORDER BY m.user_id LIMIT 1;
    IF v_other_actor IS NULL THEN RAISE EXCEPTION 'FALLO QA: falta un segundo owner existente para probar aislamiento.'; END IF;
    IF NOT has_function_privilege('authenticated',v_sig,'EXECUTE') OR
       has_function_privilege('anon',v_sig,'EXECUTE') OR has_function_privilege('service_role',v_sig,'EXECUTE') THEN
        RAISE EXCEPTION 'FALLO QA: permisos RPC incorrectos.';
    END IF;
    IF NOT EXISTS(SELECT 1 FROM pg_catalog.pg_class WHERE oid='escolar.payment_batches'::regclass AND relrowsecurity) THEN
        RAISE EXCEPTION 'FALLO QA: RLS de lotes no activo.';
    END IF;
    FOREACH v_role IN ARRAY ARRAY['anon','authenticated','service_role'] LOOP
        IF has_table_privilege(v_role,'escolar.payment_batches','SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER') OR
           has_any_column_privilege(v_role,'escolar.payment_batches','SELECT,INSERT,UPDATE,REFERENCES') THEN
            RAISE EXCEPTION 'FALLO QA: acceso directo a lotes para %.',v_role;
        END IF;
    END LOOP;
    INSERT INTO escolar.businesses(name) VALUES ('QA 17A permitido') RETURNING id INTO v_a;
    INSERT INTO escolar.businesses(name) VALUES ('QA 17A otro transporte') RETURNING id INTO v_b;
    INSERT INTO escolar.businesses(name) VALUES ('QA 17A operador') RETURNING id INTO v_op;
    INSERT INTO escolar.members(business_id,user_id,role) VALUES
        (v_a,v_actor,'owner'),(v_b,v_other_actor,'owner'),(v_op,v_actor,'operator');
    PERFORM set_config('ce.qa17.actor',v_actor::text,true);
    PERFORM set_config('ce.qa17.other_actor',v_other_actor::text,true);
    PERFORM set_config('ce.qa17.a',v_a::text,true);
    PERFORM set_config('ce.qa17.b',v_b::text,true);
    PERFORM set_config('ce.qa17.op',v_op::text,true);
    PERFORM set_config('request.jwt.claim.sub',v_actor::text,true);
    PERFORM set_config('request.jwt.claims',json_build_object('sub',v_actor,'role','authenticated')::text,true);
END;
$setup$;

SET LOCAL ROLE authenticated;
DO $fixtures$
DECLARE
    v_a uuid := current_setting('ce.qa17.a')::uuid;
    v_b uuid := current_setting('ce.qa17.b')::uuid;
    v_op uuid := current_setting('ce.qa17.op')::uuid;
    v_actor uuid := current_setting('ce.qa17.actor')::uuid;
    v_other uuid := current_setting('ce.qa17.other_actor')::uuid;
    v_month date := DATE '2027-02-01';
    v_student uuid; v_q uuid; v_invite text; v_token text;
    j integer;
BEGIN
    FOR j IN 1..5 LOOP
        v_student := public.cuantoes_escolar_create_student(v_a,'Alumno QA '||j,'Colegio QA','Responsable QA '||j,
            '0981000000',300000,5,v_month,DATE '2027-03-01',gen_random_uuid());
        SELECT installment_id INTO STRICT v_q FROM public.cuantoes_escolar_list_installments(v_a,v_month) WHERE student_id=v_student;
        PERFORM set_config('ce.qa17.q'||j,v_q::text,true);
        IF j=1 THEN
            SELECT installment_id INTO STRICT v_q FROM public.cuantoes_escolar_list_installments(v_a,DATE '2027-03-01') WHERE student_id=v_student;
            PERFORM set_config('ce.qa17.march',v_q::text,true);
        ELSIF j=2 THEN
            PERFORM public.cuantoes_escolar_record_payment(v_a,v_q,100000,'cash',gen_random_uuid());
            SELECT invitation_token INTO STRICT v_invite FROM public.cuantoes_escolar_issue_parent_invite(v_a,v_student);
            v_token := replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','');
            PERFORM set_config('ce.qa17.invite',v_invite,true);
            PERFORM set_config('ce.qa17.token',v_token,true);
        ELSIF j=3 THEN
            -- Simula un cambio de saldo ocurrido despues de que el cliente cargo la pantalla.
            PERFORM public.cuantoes_escolar_record_payment(v_a,v_q,50000,'qr',gen_random_uuid());
        END IF;
    END LOOP;
    FOR j IN 1..20 LOOP
        PERFORM public.cuantoes_escolar_create_student(v_op,'Operador QA '||j,'Colegio QA','Responsable Operador QA '||j,
            '0981000000',300000,5,v_month,v_month,gen_random_uuid());
    END LOOP;
    PERFORM set_config('request.jwt.claim.sub',v_other::text,true);
    PERFORM set_config('request.jwt.claims',json_build_object('sub',v_other,'role','authenticated')::text,true);
    v_student := public.cuantoes_escolar_create_student(v_b,'Alumno ajeno QA','Colegio QA','Responsable ajeno QA',
        '0981000000',300000,5,v_month,v_month,gen_random_uuid());
    SELECT installment_id INTO STRICT v_q FROM public.cuantoes_escolar_list_installments(v_b,v_month) WHERE student_id=v_student;
    PERFORM set_config('ce.qa17.foreign_quota',v_q::text,true);
    PERFORM set_config('request.jwt.claim.sub',v_actor::text,true);
    PERFORM set_config('request.jwt.claims',json_build_object('sub',v_actor,'role','authenticated')::text,true);
END;
$fixtures$;
RESET ROLE;
-- Solo la cuota QA creada en esta transaccion. No toca datos operativos.
UPDATE escolar.installments SET cancelled_at=now()
WHERE business_id=current_setting('ce.qa17.a')::uuid AND id=current_setting('ce.qa17.q5')::uuid;
-- Segunda cuenta con acceso al mismo negocio QA, para probar que no puede reutilizar
-- el recibo de otro actor (aunque si puede registrar sus propios pagos).
INSERT INTO escolar.members(business_id,user_id,role)
VALUES(current_setting('ce.qa17.a')::uuid,current_setting('ce.qa17.other_actor')::uuid,'operator');

DO $anon_claims$
BEGIN
    PERFORM set_config('request.jwt.claim.sub','',true);
    PERFORM set_config('request.jwt.claims','{"role":"anon"}',true);
END;
$anon_claims$;
SET LOCAL ROLE anon;
DO $parent_before$
DECLARE
    v_card jsonb; v_feb jsonb;
BEGIN
    BEGIN
        PERFORM public.cuantoes_escolar_record_payment_batch(current_setting('ce.qa17.a')::uuid,DATE '2027-02-01','cash',gen_random_uuid(),'[]'::jsonb);
        RAISE EXCEPTION 'FALLO QA: anon pudo llamar a cobros multiples.';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    PERFORM public.cuantoes_escolar_redeem_parent_invite(current_setting('ce.qa17.invite'),current_setting('ce.qa17.token'));
    v_card := public.cuantoes_escolar_parent_card(current_setting('ce.qa17.token'),2027);
    SELECT e.value INTO STRICT v_feb FROM jsonb_array_elements(v_card->'installments') AS e(value)
    WHERE e.value->>'period'='2027-02-01';
    IF (v_feb->>'applied_amount')::bigint IS DISTINCT FROM 100000::bigint OR
       (v_feb->>'pending_amount')::bigint IS DISTINCT FROM 200000::bigint THEN
        RAISE EXCEPTION 'FALLO QA: tarjeta antes del lote.';
    END IF;
END;
$parent_before$;
RESET ROLE;
DO $owner_claims$
BEGIN
    PERFORM set_config('request.jwt.claim.sub',current_setting('ce.qa17.actor'),true);
    PERFORM set_config('request.jwt.claims',json_build_object('sub',current_setting('ce.qa17.actor'),'role','authenticated')::text,true);
END;
$owner_claims$;
SET LOCAL ROLE authenticated;

DO $batches$
DECLARE
    v_a uuid := current_setting('ce.qa17.a')::uuid;
    v_b uuid := current_setting('ce.qa17.b')::uuid;
    v_op uuid := current_setting('ce.qa17.op')::uuid;
    v_actor uuid := current_setting('ce.qa17.actor')::uuid;
    v_other uuid := current_setting('ce.qa17.other_actor')::uuid;
    v_month date := DATE '2027-02-01';
    q1 uuid := current_setting('ce.qa17.q1')::uuid;
    q2 uuid := current_setting('ce.qa17.q2')::uuid;
    q3 uuid := current_setting('ce.qa17.q3')::uuid;
    q4 uuid := current_setting('ce.qa17.q4')::uuid;
    q5 uuid := current_setting('ce.qa17.q5')::uuid;
    v_march uuid := current_setting('ce.qa17.march')::uuid;
    v_foreign uuid := current_setting('ce.qa17.foreign_quota')::uuid;
    i1 jsonb := jsonb_build_object('installment_id',q1,'expected_pending',300000);
    i2 jsonb := jsonb_build_object('installment_id',q2,'expected_pending',200000);
    i3 jsonb := jsonb_build_object('installment_id',q3,'expected_pending',250000);
    i4 jsonb := jsonb_build_object('installment_id',q4,'expected_pending',300000);
    v_items jsonb := jsonb_build_array(i1,i2);
    v_batch uuid := gen_random_uuid();
    v_batch2 uuid := gen_random_uuid();
    v_result jsonb; v_retry jsonb; v_bad jsonb; v_op_items jsonb; v_payment uuid;
    d record;
BEGIN
    -- Malformed/duplicate payloads, foreign, cancelled, wrong period, stale balance.
    FOR v_bad IN SELECT x.payload FROM (VALUES
        (NULL::jsonb), ('null'::jsonb), ('{}'::jsonb), ('[]'::jsonb), ('[1]'::jsonb),
        (jsonb_build_array(i1,i1)),
        (jsonb_build_array(i1,jsonb_build_object('installment_id',q2,'expected_pending','200000'))),
        (jsonb_build_array(i1,jsonb_build_object('installment_id',q2,'expected_pending',200000.5))),
        (jsonb_build_array(i1,jsonb_build_object('installment_id',q2,'expected_pending',0))),
        (jsonb_build_array(i1,jsonb_build_object('installment_id',q2,'expected_pending',100000001))),
        (jsonb_build_array(i1,jsonb_build_object('installment_id',q2))),
        (jsonb_build_array(i1,jsonb_build_object('installment_id','no-es-uuid','expected_pending',100))),
        (jsonb_build_array(i1,i2||jsonb_build_object('extra',true))),
        (jsonb_build_array(i1,jsonb_build_object('installment_id',v_foreign,'expected_pending',300000))),
        (jsonb_build_array(i1,jsonb_build_object('installment_id',v_march,'expected_pending',300000))),
        (jsonb_build_array(i1,jsonb_build_object('installment_id',q5,'expected_pending',300000))),
        (jsonb_build_array(i1,jsonb_build_object('installment_id',q3,'expected_pending',300000))),
        (jsonb_build_array(i1,jsonb_build_object('installment_id',q2,'expected_pending',199999))),
        (jsonb_build_array(i1,jsonb_build_object('installment_id',gen_random_uuid(),'expected_pending',300000)))
    ) AS x(payload) LOOP
        BEGIN
            PERFORM public.cuantoes_escolar_record_payment_batch(v_a,v_month,'transfer',gen_random_uuid(),v_bad);
            RAISE EXCEPTION 'FALLO QA: lote invalido aceptado.';
        EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    END LOOP;
    BEGIN
        PERFORM public.cuantoes_escolar_record_payment_batch(v_a,v_month+1,'transfer',gen_random_uuid(),v_items);
        RAISE EXCEPTION 'FALLO QA: periodo invalido aceptado.';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_record_payment_batch(v_a,v_month,'invalid',gen_random_uuid(),v_items);
        RAISE EXCEPTION 'FALLO QA: metodo invalido aceptado.';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_record_payment_batch(v_a,v_month,'transfer',NULL,v_items);
        RAISE EXCEPTION 'FALLO QA: lote sin identificador aceptado.';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_record_payment_batch(v_b,v_month,'transfer',gen_random_uuid(),jsonb_build_array(jsonb_build_object('installment_id',v_foreign,'expected_pending',300000)));
        RAISE EXCEPTION 'FALLO QA: acceso cruzado a transporte ajeno.';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    IF (SELECT count(*) FROM public.cuantoes_escolar_list_payments(v_a,v_month))<>2 OR
       (SELECT pending_amount FROM public.cuantoes_escolar_list_installments(v_a,v_month) WHERE installment_id=q1) IS DISTINCT FROM 300000::bigint THEN
        RAISE EXCEPTION 'FALLO QA: hubo pagos en un lote rechazado.';
    END IF;

    -- Test rollback even after successful writes: a deliberate exception aborts
    -- a nested subtransaction containing the payment, allocations and receipt.
    -- Reusing the same batch ID below must create the real QA receipt, not replay it.
    BEGIN
        v_result := public.cuantoes_escolar_record_payment_batch(v_a,v_month,'transfer',v_batch,v_items);
        IF (v_result->>'payment_count')::integer IS DISTINCT FROM 2 THEN
            RAISE EXCEPTION 'FALLO QA: lote previo a prueba de rollback.';
        END IF;
        RAISE EXCEPTION USING ERRCODE='P7717', MESSAGE='Rollback deliberado QA, no persistir lote';
    EXCEPTION WHEN SQLSTATE 'P7717' THEN NULL; END;
    IF (SELECT count(*) FROM public.cuantoes_escolar_list_payments(v_a,v_month))<>2 OR
       (SELECT pending_amount FROM public.cuantoes_escolar_list_installments(v_a,v_month) WHERE installment_id=q1) IS DISTINCT FROM 300000::bigint THEN
        RAISE EXCEPTION 'FALLO QA: rollback tras escrituras no restauro saldos e historial.';
    END IF;

    -- Successful batch includes a previously partial installment. Order independent retry.
    v_result := public.cuantoes_escolar_record_payment_batch(v_a,v_month,'transfer',v_batch,v_items);
    IF (v_result->>'payment_count')::integer IS DISTINCT FROM 2 OR
       (v_result->>'total_amount')::bigint IS DISTINCT FROM 500000::bigint OR
       (v_result->>'replayed')::boolean IS DISTINCT FROM false OR jsonb_array_length(v_result->'payments') IS DISTINCT FROM 2 THEN
        RAISE EXCEPTION 'FALLO QA: recibo inicial incorrecto.';
    END IF;
    v_retry := public.cuantoes_escolar_record_payment_batch(v_a,v_month,'transfer',v_batch,jsonb_build_array(i2,i1));
    IF v_retry->'payments' IS DISTINCT FROM v_result->'payments' OR
       (v_retry->>'replayed')::boolean IS DISTINCT FROM true OR
       (v_retry->>'voided_count')::integer IS DISTINCT FROM 0 THEN
        RAISE EXCEPTION 'FALLO QA: reintento duplicado o recibo distinto.';
    END IF;
    IF (SELECT count(*) FROM public.cuantoes_escolar_list_installments(v_a,v_month) WHERE installment_id IN(q1,q2) AND pending_amount=0 AND payment_status='paid')<>2 OR
       (SELECT count(*) FROM public.cuantoes_escolar_list_payments(v_a,v_month))<>4 THEN
        RAISE EXCEPTION 'FALLO QA: saldos o historial incorrectos tras lote.';
    END IF;
    BEGIN
        PERFORM public.cuantoes_escolar_record_payment_batch(v_a,v_month,'transfer',v_batch,jsonb_build_array(i1));
        RAISE EXCEPTION 'FALLO QA: mismo lote con seleccion distinta.';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_record_payment_batch(v_a,v_month,'cash',v_batch,v_items);
        RAISE EXCEPTION 'FALLO QA: mismo lote con metodo distinto.';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_record_payment_batch(v_a,DATE '2027-03-01','transfer',v_batch,v_items);
        RAISE EXCEPTION 'FALLO QA: mismo lote con mes distinto.';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_record_payment_batch(v_a,v_month,'cash',gen_random_uuid(),jsonb_build_array(i4,i1));
        RAISE EXCEPTION 'FALLO QA: lote nuevo incluye cuota ya pagada.';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    PERFORM set_config('request.jwt.claim.sub',v_other::text,true);
    PERFORM set_config('request.jwt.claims',json_build_object('sub',v_other,'role','authenticated')::text,true);
    BEGIN
        PERFORM public.cuantoes_escolar_record_payment_batch(v_a,v_month,'transfer',v_batch,v_items);
        RAISE EXCEPTION 'FALLO QA: otro actor reutilizo un lote.';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    PERFORM set_config('request.jwt.claim.sub',v_actor::text,true);
    PERFORM set_config('request.jwt.claims',json_build_object('sub',v_actor,'role','authenticated')::text,true);

    -- Another group during the same day, with a different common method.
    v_retry := public.cuantoes_escolar_record_payment_batch(v_a,v_month,'cash',v_batch2,jsonb_build_array(i3,i4));
    IF (v_retry->>'total_amount')::bigint IS DISTINCT FROM 550000::bigint THEN
        RAISE EXCEPTION 'FALLO QA: segundo lote incorrecto.';
    END IF;
    SELECT * INTO STRICT d FROM public.cuantoes_escolar_dashboard(v_month) WHERE business_id=v_a;
    IF d.expected_amount<>1200000 OR d.applied_amount<>1200000 OR d.pending_amount<>0 OR d.period_installments<>4 THEN
        RAISE EXCEPTION 'FALLO QA: dashboard despues de dos lotes.';
    END IF;
    IF EXISTS(SELECT 1 FROM public.cuantoes_escolar_list_installments(v_a,DATE '2027-03-01') WHERE applied_amount<>0) THEN
        RAISE EXCEPTION 'FALLO QA: otro mes afectado.';
    END IF;
    SELECT (e.value->>'payment_id')::uuid INTO STRICT v_payment
    FROM jsonb_array_elements(v_result->'payments') AS e(value) WHERE (e.value->>'installment_id')::uuid=q2;
    PERFORM set_config('ce.qa17.batch',v_batch::text,true);
    PERFORM set_config('ce.qa17.items',v_items::text,true);
    PERFORM set_config('ce.qa17.payment',v_payment::text,true);
    PERFORM set_config('ce.qa17.receipt',(v_result->'payments')::text,true);

    -- 20-item boundary and operator permissions. The 21st must be rejected.
    SELECT jsonb_agg(jsonb_build_object('installment_id',installment_id,'expected_pending',pending_amount))
    INTO v_op_items FROM public.cuantoes_escolar_list_installments(v_op,v_month);
    IF jsonb_array_length(v_op_items) IS DISTINCT FROM 20 THEN RAISE EXCEPTION 'FALLO QA: fixtures operador.'; END IF;
    BEGIN
        PERFORM public.cuantoes_escolar_record_payment_batch(v_op,v_month,'qr',gen_random_uuid(),v_op_items||jsonb_build_array(i1));
        RAISE EXCEPTION 'FALLO QA: 21 cuotas aceptadas.';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    v_result := public.cuantoes_escolar_record_payment_batch(v_op,v_month,'qr',gen_random_uuid(),v_op_items);
    IF (v_result->>'payment_count')::integer IS DISTINCT FROM 20 OR (v_result->>'total_amount')::bigint IS DISTINCT FROM 6000000::bigint THEN
        RAISE EXCEPTION 'FALLO QA: lote de operador incorrecto.';
    END IF;
    BEGIN
        PERFORM public.cuantoes_escolar_void_payment(v_op,(v_result->'payments'->0->>'payment_id')::uuid,'QA anulacion operador');
        RAISE EXCEPTION 'FALLO QA: operador pudo anular.';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END;
$batches$;
RESET ROLE;

DO $anon_claims$
BEGIN
    PERFORM set_config('request.jwt.claim.sub','',true);
    PERFORM set_config('request.jwt.claims','{"role":"anon"}',true);
END;
$anon_claims$;
SET LOCAL ROLE anon;
DO $parent_after$
DECLARE v_card jsonb; v_feb jsonb;
BEGIN
    v_card := public.cuantoes_escolar_parent_card(current_setting('ce.qa17.token'),2027);
    SELECT e.value INTO STRICT v_feb FROM jsonb_array_elements(v_card->'installments') AS e(value) WHERE e.value->>'period'='2027-02-01';
    IF (v_feb->>'applied_amount')::bigint IS DISTINCT FROM 300000::bigint OR
       (v_feb->>'pending_amount')::bigint IS DISTINCT FROM 0::bigint OR
       v_feb->>'payment_status' IS DISTINCT FROM 'paid' OR
       jsonb_array_length(v_feb->'payments') IS DISTINCT FROM 2 THEN
        RAISE EXCEPTION 'FALLO QA: tarjeta familiar no refleja el lote.';
    END IF;
END;
$parent_after$;
RESET ROLE;
DO $owner_claims$
BEGIN
    PERFORM set_config('request.jwt.claim.sub',current_setting('ce.qa17.actor'),true);
    PERFORM set_config('request.jwt.claims',json_build_object('sub',current_setting('ce.qa17.actor'),'role','authenticated')::text,true);
END;
$owner_claims$;
SET LOCAL ROLE authenticated;
DO $void_retry$
DECLARE
    v_a uuid := current_setting('ce.qa17.a')::uuid;
    v_batch uuid := current_setting('ce.qa17.batch')::uuid;
    v_payment uuid := current_setting('ce.qa17.payment')::uuid;
    q2 uuid := current_setting('ce.qa17.q2')::uuid;
    v_month date := DATE '2027-02-01';
    v_result jsonb;
BEGIN
    PERFORM public.cuantoes_escolar_void_payment(v_a,v_payment,'QA anulacion individual de lote');
    v_result := public.cuantoes_escolar_record_payment_batch(v_a,v_month,'transfer',v_batch,current_setting('ce.qa17.items')::jsonb);
    IF (v_result->>'replayed')::boolean IS DISTINCT FROM true OR (v_result->>'voided_count')::integer IS DISTINCT FROM 1 OR
       v_result->'payments' IS DISTINCT FROM current_setting('ce.qa17.receipt')::jsonb THEN
        RAISE EXCEPTION 'FALLO QA: reintento tras anulacion no conserva recibo.';
    END IF;
    IF (SELECT pending_amount FROM public.cuantoes_escolar_list_installments(v_a,v_month) WHERE installment_id=q2) IS DISTINCT FROM 200000::bigint THEN
        RAISE EXCEPTION 'FALLO QA: anulacion no restauro saldo o reintento lo cobro de nuevo.';
    END IF;
END;
$void_retry$;
RESET ROLE;

DO $check$
DECLARE v_a uuid := current_setting('ce.qa17.a')::uuid;
        v_b uuid := current_setting('ce.qa17.b')::uuid;
        v_op uuid := current_setting('ce.qa17.op')::uuid;
BEGIN
    IF (SELECT count(*) FROM escolar.payments WHERE business_id=v_a)<>6 OR
       (SELECT count(*) FROM escolar.allocations WHERE business_id=v_a)<>6 OR
       (SELECT count(*) FROM escolar.payments WHERE business_id=v_a AND voided_at IS NOT NULL)<>1 OR
       (SELECT count(*) FROM escolar.payment_batches WHERE business_id=v_a)<>2 OR
       (SELECT sum(total_amount) FROM escolar.payment_batches WHERE business_id=v_a) IS DISTINCT FROM 1050000::numeric OR
       (SELECT count(*) FROM escolar.audit_log WHERE business_id=v_a AND event='payment_recorded')<>6 OR
       (SELECT count(*) FROM escolar.audit_log WHERE business_id=v_a AND event='payment_batch_recorded')<>2 OR
       (SELECT count(*) FROM escolar.audit_log WHERE business_id=v_a AND event='payment_voided')<>1 OR
       (SELECT count(*) FROM escolar.payments WHERE business_id=v_op)<>20 OR
       (SELECT count(*) FROM escolar.allocations WHERE business_id=v_op)<>20 OR
       (SELECT count(*) FROM escolar.payment_batches WHERE business_id=v_op)<>1 OR
       EXISTS(SELECT 1 FROM escolar.payments WHERE business_id=v_b) OR
       EXISTS(SELECT 1 FROM escolar.payment_batches WHERE business_id=v_b) THEN
        RAISE EXCEPTION 'FALLO QA: duplicados, aislamiento, recibos o auditoria.';
    END IF;
END;
$check$;
ROLLBACK;
SELECT 'OK: cobros multiples, saldos, reintentos, aislamiento, operador, tarjeta familiar y anulacion; datos temporales revertidos' AS resultado;
