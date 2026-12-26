-- Run the entire file as postgres in Supabase SQL Editor, after migration 04A.
-- Temporary businesses use an existing auth user. No real students/payments are changed.
BEGIN;
DO $setup$
DECLARE
    v_actor uuid;
    v_allowed uuid;
    v_denied uuid;
    v_operator uuid;
    v_signature text;
BEGIN
    SELECT m.user_id INTO v_actor FROM escolar.members m WHERE m.role = 'owner' LIMIT 1;
    IF v_actor IS NULL THEN RAISE EXCEPTION 'FALLO: falta un usuario propietario para la prueba'; END IF;
    FOREACH v_signature IN ARRAY ARRAY[
        'public.cuantoes_escolar_list_installments(uuid,date)',
        'public.cuantoes_escolar_record_payment(uuid,uuid,bigint,text,uuid)',
        'public.cuantoes_escolar_list_payments(uuid,date)',
        'public.cuantoes_escolar_void_payment(uuid,uuid,text)'
    ] LOOP
        IF has_function_privilege('anon', v_signature, 'EXECUTE')
           OR NOT has_function_privilege('authenticated', v_signature, 'EXECUTE') THEN
            RAISE EXCEPTION 'FALLO: permisos de RPC incorrectos: %', v_signature;
        END IF;
    END LOOP;
    IF has_function_privilege('authenticated', 'escolar.require_payment_member(uuid,boolean,boolean)', 'EXECUTE') THEN
        RAISE EXCEPTION 'FALLO: acceso directo a funcion interna';
    END IF;
    IF has_any_column_privilege('authenticated','escolar.payments','INSERT')
       OR has_any_column_privilege('authenticated','escolar.payments','UPDATE')
       OR has_table_privilege('authenticated','escolar.payments','DELETE')
       OR has_any_column_privilege('authenticated','escolar.allocations','INSERT')
       OR has_any_column_privilege('authenticated','escolar.allocations','UPDATE')
       OR has_table_privilege('authenticated','escolar.allocations','DELETE') THEN
        RAISE EXCEPTION 'FALLO: escritura directa habilitada';
    END IF;
    INSERT INTO escolar.businesses(name) VALUES ('QA cobros permitido') RETURNING id INTO v_allowed;
    INSERT INTO escolar.businesses(name) VALUES ('QA cobros denegado') RETURNING id INTO v_denied;
    INSERT INTO escolar.businesses(name) VALUES ('QA cobros operador') RETURNING id INTO v_operator;
    INSERT INTO escolar.members(business_id,user_id,role) VALUES (v_allowed,v_actor,'owner'), (v_operator,v_actor,'operator');
    PERFORM set_config('ce.qa04.allowed',v_allowed::text,true);
    PERFORM set_config('ce.qa04.denied',v_denied::text,true);
    PERFORM set_config('ce.qa04.operator',v_operator::text,true);
    PERFORM set_config('request.jwt.claim.sub',v_actor::text,true);
    PERFORM set_config('request.jwt.claims',json_build_object('sub',v_actor,'role','authenticated')::text,true);
END;
$setup$;
SET LOCAL ROLE authenticated;
DO $test$
DECLARE
    v_allowed uuid := current_setting('ce.qa04.allowed')::uuid;
    v_denied uuid := current_setting('ce.qa04.denied')::uuid;
    v_operator uuid := current_setting('ce.qa04.operator')::uuid;
    v_month date := DATE '2027-02-01';
    v_student uuid;
    v_installment uuid;
    v_other_installment uuid;
    v_request uuid := gen_random_uuid();
    v_partial uuid;
    v_full uuid;
    v_replacement uuid;
    v_operator_payment uuid;
    r record;
    d record;
BEGIN
    v_student := public.cuantoes_escolar_create_student(v_allowed,'Alumno cobros QA','Colegio QA','Responsable QA','0981000000',300000,5,v_month,'2027-11-01',gen_random_uuid());
    SELECT * INTO STRICT r FROM public.cuantoes_escolar_list_installments(v_allowed,v_month);
    v_installment := r.installment_id;
    IF r.student_id IS DISTINCT FROM v_student OR r.expected_amount <> 300000 OR r.applied_amount <> 0 OR r.pending_amount <> 300000 THEN
        RAISE EXCEPTION 'FALLO: cuota inicial incorrecta';
    END IF;
    v_partial := public.cuantoes_escolar_record_payment(v_allowed,v_installment,100000,'transfer',v_request);
    IF public.cuantoes_escolar_record_payment(v_allowed,v_installment,100000,'transfer',v_request) IS DISTINCT FROM v_partial THEN
        RAISE EXCEPTION 'FALLO: reintento no idempotente';
    END IF;
    SELECT * INTO STRICT r FROM public.cuantoes_escolar_list_installments(v_allowed,v_month);
    IF r.applied_amount <> 100000 OR r.pending_amount <> 200000 OR r.payment_status <> 'partial' THEN
        RAISE EXCEPTION 'FALLO: saldo parcial incorrecto';
    END IF;
    SELECT * INTO STRICT d FROM public.cuantoes_escolar_dashboard(v_month) WHERE business_id = v_allowed;
    IF d.expected_amount <> 300000 OR d.applied_amount <> 100000 OR d.pending_amount <> 200000 THEN
        RAISE EXCEPTION 'FALLO: dashboard no actualizado';
    END IF;
    BEGIN
        PERFORM public.cuantoes_escolar_record_payment(v_allowed,v_installment,200001,'cash',gen_random_uuid());
        RAISE EXCEPTION 'FALLO: sobrepago aceptado';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    BEGIN
        PERFORM public.cuantoes_escolar_record_payment(v_allowed,v_installment,0,'cash',gen_random_uuid());
        RAISE EXCEPTION 'FALLO: importe cero aceptado';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    BEGIN
        PERFORM public.cuantoes_escolar_record_payment(v_allowed,v_installment,100000,'cash',v_request);
        RAISE EXCEPTION 'FALLO: mismo identificador con datos distintos aceptado';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    BEGIN
        PERFORM public.cuantoes_escolar_record_payment(v_allowed,v_installment,100000,'invalid',gen_random_uuid());
        RAISE EXCEPTION 'FALLO: medio de pago invalido aceptado';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    v_full := public.cuantoes_escolar_record_payment(v_allowed,v_installment,200000,'cash',gen_random_uuid());
    SELECT * INTO STRICT r FROM public.cuantoes_escolar_list_installments(v_allowed,v_month);
    IF r.applied_amount <> 300000 OR r.pending_amount <> 0 OR r.payment_status <> 'paid' THEN
        RAISE EXCEPTION 'FALLO: cancelacion total incorrecta';
    END IF;
    IF (SELECT count(*) FROM public.cuantoes_escolar_list_payments(v_allowed,v_month)) <> 2 THEN
        RAISE EXCEPTION 'FALLO: historial incorrecto o duplicado';
    END IF;
    BEGIN
        PERFORM public.cuantoes_escolar_record_payment(v_allowed,v_installment,1,'cash',gen_random_uuid());
        RAISE EXCEPTION 'FALLO: pago adicional sobre cuota cancelada';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    PERFORM public.cuantoes_escolar_void_payment(v_allowed,v_full,'Error de registro QA');
    PERFORM public.cuantoes_escolar_void_payment(v_allowed,v_full,'Error de registro QA');
    SELECT * INTO STRICT r FROM public.cuantoes_escolar_list_installments(v_allowed,v_month);
    IF r.applied_amount <> 100000 OR r.pending_amount <> 200000 OR r.payment_status <> 'partial' THEN
        RAISE EXCEPTION 'FALLO: anulacion no restituyo saldo';
    END IF;
    SELECT * INTO STRICT r FROM public.cuantoes_escolar_list_payments(v_allowed,v_month) WHERE payment_id = v_full;
    IF r.voided_at IS NULL OR r.void_reason IS DISTINCT FROM 'Error de registro QA' THEN
        RAISE EXCEPTION 'FALLO: historial no conserva la anulacion';
    END IF;
    v_replacement := public.cuantoes_escolar_record_payment(v_allowed,v_installment,200000,'qr',gen_random_uuid());
    SELECT * INTO STRICT d FROM public.cuantoes_escolar_dashboard(v_month) WHERE business_id = v_allowed;
    IF d.expected_amount <> 300000 OR d.applied_amount <> 300000 OR d.pending_amount <> 0 THEN
        RAISE EXCEPTION 'FALLO: dashboard final incorrecto';
    END IF;
    SELECT * INTO STRICT r FROM public.cuantoes_escolar_list_installments(v_allowed,DATE '2027-03-01');
    IF r.applied_amount <> 0 OR r.pending_amount <> 300000 THEN
        RAISE EXCEPTION 'FALLO: pago afecto otro periodo';
    END IF;
    BEGIN
        PERFORM 1 FROM public.cuantoes_escolar_list_installments(v_denied,v_month);
        RAISE EXCEPTION 'FALLO: lectura de cuotas de otro transporte';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM 1 FROM public.cuantoes_escolar_list_payments(v_denied,v_month);
        RAISE EXCEPTION 'FALLO: lectura de pagos de otro transporte';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM public.cuantoes_escolar_record_payment(v_denied,v_installment,1,'cash',gen_random_uuid());
        RAISE EXCEPTION 'FALLO: escritura de pago en otro transporte';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM public.cuantoes_escolar_void_payment(v_denied,v_partial,'Error QA');
        RAISE EXCEPTION 'FALLO: anulacion en otro transporte';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    PERFORM public.cuantoes_escolar_create_student(v_operator,'Alumno operador QA',NULL,'Responsable QA','0981000000',300000,5,v_month,v_month,gen_random_uuid());
    SELECT installment_id INTO STRICT v_other_installment FROM public.cuantoes_escolar_list_installments(v_operator,v_month);
    BEGIN
        PERFORM public.cuantoes_escolar_record_payment(v_operator,v_installment,1,'cash',gen_random_uuid());
        RAISE EXCEPTION 'FALLO: cuota ajena aceptada con negocio autorizado';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    BEGIN
        PERFORM public.cuantoes_escolar_void_payment(v_allowed,gen_random_uuid(),'Error QA');
        RAISE EXCEPTION 'FALLO: anulacion de pago inexistente';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    v_operator_payment := public.cuantoes_escolar_record_payment(v_operator,v_other_installment,50000,'cash',gen_random_uuid());
    BEGIN
        PERFORM public.cuantoes_escolar_void_payment(v_operator,v_operator_payment,'Error QA');
        RAISE EXCEPTION 'FALLO: operador puede anular';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    PERFORM set_config('request.jwt.claim.sub',gen_random_uuid()::text,true);
    PERFORM set_config('request.jwt.claims','{}',true);
    BEGIN
        PERFORM 1 FROM public.cuantoes_escolar_list_installments(v_allowed,v_month);
        RAISE EXCEPTION 'FALLO: usuario sin membresia accedio a cuotas';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$test$;
RESET ROLE;
DO $check$
DECLARE
    v_allowed uuid := current_setting('ce.qa04.allowed')::uuid;
    v_denied uuid := current_setting('ce.qa04.denied')::uuid;
BEGIN
    IF (SELECT count(*) FROM escolar.payments WHERE business_id = v_allowed) <> 3
       OR (SELECT count(*) FROM escolar.allocations WHERE business_id = v_allowed) <> 3
       OR (SELECT count(*) FROM escolar.payments WHERE business_id = v_allowed AND voided_at IS NOT NULL) <> 1
       OR (SELECT count(*) FROM escolar.audit_log WHERE business_id = v_allowed AND event = 'payment_recorded') <> 3
       OR (SELECT count(*) FROM escolar.audit_log WHERE business_id = v_allowed AND event = 'payment_voided') <> 1
       OR EXISTS (SELECT 1 FROM escolar.payments WHERE business_id = v_denied) THEN
        RAISE EXCEPTION 'FALLO: auditoria, duplicados o aislamiento incorrectos';
    END IF;
END;
$check$;
ROLLBACK;
SELECT 'OK: cobros parciales, completos, anulaciones y aislamiento; datos temporales revertidos' AS resultado;
