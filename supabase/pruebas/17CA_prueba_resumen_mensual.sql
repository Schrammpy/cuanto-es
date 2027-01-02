-- QA 17C-A. Ejecutar COMPLETO como postgres. No modifica las Demos existentes.
-- Fixtures historicos para comprobar limites de mes y fechas de Paraguay.
BEGIN;
DO $setup$
DECLARE
    v_actor uuid; v_other uuid; v_a uuid; v_b uuid; v_empty uuid;
    v_customer uuid; v_student uuid; v_contract uuid; v_q uuid;
    v_payment uuid; v_qs uuid[] := ARRAY[]::uuid[];
    v_names text[] := ARRAY['QA Pagado','QA Parcial','QA Anulado','QA Cancelado','QA Febrero','QA Abril'];
    v_months date[] := ARRAY[DATE '2026-03-01',DATE '2026-03-01',DATE '2026-03-01',DATE '2026-03-01',DATE '2026-02-01',DATE '2026-04-01'];
    j int; r record;
    v_sig text := 'public.cuantoes_escolar_monthly_report(uuid,date)';
BEGIN
    SELECT m.user_id INTO v_actor FROM escolar.members m JOIN escolar.businesses b ON b.id=m.business_id
    WHERE m.role='owner' AND b.name='Transporte Escolar Mi Primer Viaje - DEMO' ORDER BY m.user_id LIMIT 1;
    SELECT m.user_id INTO v_other FROM escolar.members m WHERE m.role='owner' AND m.user_id<>v_actor ORDER BY m.user_id LIMIT 1;
    IF v_actor IS NULL OR v_other IS NULL THEN RAISE EXCEPTION 'QA 17C-A: faltan las dos cuentas de referencia.'; END IF;
    IF NOT has_function_privilege('authenticated',v_sig,'EXECUTE') OR has_function_privilege('anon',v_sig,'EXECUTE')
       OR has_function_privilege('service_role',v_sig,'EXECUTE') THEN RAISE EXCEPTION 'QA 17C-A: grants incorrectos.'; END IF;
    INSERT INTO escolar.businesses(name) VALUES('QA 17C-A principal') RETURNING id INTO v_a;
    INSERT INTO escolar.businesses(name) VALUES('QA 17C-A ajeno') RETURNING id INTO v_b;
    INSERT INTO escolar.businesses(name) VALUES('QA 17C-A vacio') RETURNING id INTO v_empty;
    INSERT INTO escolar.members(business_id,user_id,role) VALUES(v_a,v_actor,'owner'),(v_a,v_other,'operator'),(v_b,v_other,'owner'),(v_empty,v_actor,'owner');
    FOR j IN 1..6 LOOP
        INSERT INTO escolar.customers(business_id,name,whatsapp) VALUES(v_a,'Responsable privado QA','+595981000000') RETURNING id INTO v_customer;
        INSERT INTO escolar.students(business_id,customer_id,name,school) VALUES(v_a,v_customer,v_names[j],'Colegio privado QA') RETURNING id INTO v_student;
        INSERT INTO escolar.contracts(business_id,student_id,starts_on,ends_on,monthly_fee,due_day)
        VALUES(v_a,v_student,v_months[j],(v_months[j]+interval '1 month - 1 day')::date,300000,5) RETURNING id INTO v_contract;
        INSERT INTO escolar.installments(business_id,contract_id,period,due_on,amount,cancelled_at)
        VALUES(v_a,v_contract,v_months[j],v_months[j]+4,300000,CASE WHEN j=4 THEN now() ELSE NULL END) RETURNING id INTO v_q;
        v_qs:=array_append(v_qs,v_q);
        IF j=2 THEN
            INSERT INTO escolar.review_requests(business_id,student_id,installment_id,customer_id,request_id,reason,note)
            VALUES(v_a,v_student,v_q,v_customer,gen_random_uuid(),'missing_payment','Nota privada QA');
        END IF;
    END LOOP;
    -- Local times immediately before/after the month boundary. All fixtures are private and rolled back.
    FOR r IN SELECT * FROM (VALUES
        (1,300000,'transfer',TIMESTAMP '2026-02-28 23:59:59',NULL::timestamp),
        (2,100000,'cash',TIMESTAMP '2026-03-01 00:00:00',NULL::timestamp),
        (2,50000,'qr',TIMESTAMP '2026-04-01 00:00:00',NULL::timestamp),
        (3,300000,'transfer',TIMESTAMP '2026-03-31 23:59:59',TIMESTAMP '2026-04-01 00:00:00'),
        (5,200000,'transfer',TIMESTAMP '2026-03-15 12:00:00',NULL::timestamp),
        (6,300000,'qr',TIMESTAMP '2026-03-20 12:00:00',NULL::timestamp),
        (5,50000,'other',TIMESTAMP '2026-02-28 12:00:00',TIMESTAMP '2026-03-02 12:00:00')
    ) t(q_idx,amount,method,received,voided) LOOP
        INSERT INTO escolar.payments(business_id,amount,method,received_at,recorded_by,request_id,voided_at,voided_by,void_reason)
        VALUES(v_a,r.amount,r.method,r.received AT TIME ZONE 'America/Asuncion',v_actor,gen_random_uuid(),
            r.voided AT TIME ZONE 'America/Asuncion',CASE WHEN r.voided IS NOT NULL THEN v_actor END,
            CASE WHEN r.voided IS NOT NULL THEN 'Motivo privado QA' END) RETURNING id INTO v_payment;
        INSERT INTO escolar.allocations(business_id,payment_id,installment_id,amount) VALUES(v_a,v_payment,v_qs[r.q_idx],r.amount);
    END LOOP;
    -- A different business with data to catch missing business filters.
    INSERT INTO escolar.customers(business_id,name,whatsapp) VALUES(v_b,'Responsable ajeno QA','+595981000000') RETURNING id INTO v_customer;
    INSERT INTO escolar.students(business_id,customer_id,name) VALUES(v_b,v_customer,'Alumno ajeno QA') RETURNING id INTO v_student;
    INSERT INTO escolar.contracts(business_id,student_id,starts_on,ends_on,monthly_fee)
    VALUES(v_b,v_student,DATE '2026-03-01',DATE '2026-03-31',999999) RETURNING id INTO v_contract;
    INSERT INTO escolar.installments(business_id,contract_id,period,due_on,amount)
    VALUES(v_b,v_contract,DATE '2026-03-01',DATE '2026-03-05',999999) RETURNING id INTO v_q;
    INSERT INTO escolar.payments(business_id,amount,method,received_at,recorded_by,request_id)
    VALUES(v_b,999999,'cash',TIMESTAMP '2026-03-15 12:00:00' AT TIME ZONE 'America/Asuncion',v_other,gen_random_uuid()) RETURNING id INTO v_payment;
    INSERT INTO escolar.allocations(business_id,payment_id,installment_id,amount) VALUES(v_b,v_payment,v_q,999999);
    PERFORM set_config('ce.qa17c.a',v_a::text,true);
    PERFORM set_config('ce.qa17c.b',v_b::text,true);
    PERFORM set_config('ce.qa17c.empty',v_empty::text,true);
    PERFORM set_config('ce.qa17c.actor',v_actor::text,true);
    PERFORM set_config('ce.qa17c.other',v_other::text,true);
    PERFORM set_config('request.jwt.claim.sub',v_actor::text,true);
    PERFORM set_config('request.jwt.claims',json_build_object('sub',v_actor,'role','authenticated')::text,true);
END;
$setup$;

SET LOCAL ROLE authenticated;
DO $checks$
DECLARE
    v_a uuid:=current_setting('ce.qa17c.a')::uuid;
    v_b uuid:=current_setting('ce.qa17c.b')::uuid;
    v_empty uuid:=current_setting('ce.qa17c.empty')::uuid;
    d jsonb; q jsonb; m jsonb;
    v_expected jsonb;
BEGIN
    d:=public.cuantoes_escolar_monthly_report(v_a,DATE '2026-03-01');
    q:=d->'quota_summary'; m:=d->'movement_summary';
    v_expected:='{"quota_count":4,"students_with_dues":3,"paid_count":1,"partial_count":1,"unpaid_count":1,"cancelled_count":1,"overdue_count":2,"expected_amount":900000,"applied_amount":450000,"pending_amount":450000,"overdue_amount":450000,"not_overdue_amount":0,"cancelled_nominal_amount":300000,"pending_review_count":1}'::jsonb;
    IF NOT coalesce(q @> v_expected,false) THEN RAISE EXCEPTION 'QA 17C-A: resumen de cuotas incorrecto: %',q; END IF;
    v_expected:='{"registered_count":4,"registered_valid_count":3,"registered_gross_amount":900000,"registered_voided_amount":300000,"registered_valid_amount":600000,"voided_in_period_count":1,"voided_in_period_amount":50000,"linked_voided_count":1}'::jsonb;
    IF NOT coalesce(m @> v_expected,false) THEN RAISE EXCEPTION 'QA 17C-A: resumen de movimientos incorrecto: %',m; END IF;
    IF jsonb_array_length(d->'installments') IS DISTINCT FROM 4 OR jsonb_array_length(d->'payments') IS DISTINCT FROM 7
       OR jsonb_array_length(d->'methods') IS DISTINCT FROM 4 THEN RAISE EXCEPTION 'QA 17C-A: detalle incompleto.'; END IF;
    IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(d->'installments') x WHERE x @> '{"student_name":"QA Parcial","status":"partial","overdue":true,"pending_amount":150000,"pending_reviews":1}')
       OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(d->'installments') x WHERE x @> '{"student_name":"QA Cancelado","status":"cancelled","expected_amount":0,"pending_amount":0}') THEN
        RAISE EXCEPTION 'QA 17C-A: parcial vencido o cancelacion incorrectos.';
    END IF;
    IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(d->'methods') x WHERE x @> '{"method":"transfer","gross_amount":500000,"voided_amount":300000,"valid_amount":200000}')
       OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(d->'methods') x WHERE x @> '{"method":"cash","valid_amount":100000}')
       OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(d->'methods') x WHERE x @> '{"method":"qr","valid_amount":300000}') THEN
        RAISE EXCEPTION 'QA 17C-A: medios de pago incorrectos.';
    END IF;
    IF d::text LIKE '%Alumno ajeno QA%' OR d::text LIKE '%Responsable privado QA%' OR d::text LIKE '%Colegio privado QA%'
       OR d::text LIKE '%+595981000000%' OR d::text LIKE '%Nota privada QA%' OR d::text LIKE '%Motivo privado QA%' THEN
        RAISE EXCEPTION 'QA 17C-A: datos ajenos o innecesarios en la respuesta.';
    END IF;
    BEGIN
        PERFORM public.cuantoes_escolar_monthly_report(v_b,DATE '2026-03-01');
        RAISE EXCEPTION 'QA 17C-A: acceso ajeno permitido.';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_monthly_report(v_a,DATE '2026-03-02');
        RAISE EXCEPTION 'QA 17C-A: periodo invalido permitido.';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_monthly_report(v_a,NULL);
        RAISE EXCEPTION 'QA 17C-A: periodo nulo permitido.';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    d:=public.cuantoes_escolar_monthly_report(v_empty,DATE '2026-03-01');
    IF d->'installments' IS DISTINCT FROM '[]'::jsonb OR d->'payments' IS DISTINCT FROM '[]'::jsonb
        OR NOT coalesce(d->'quota_summary' @> '{"expected_amount":0,"applied_amount":0,"pending_amount":0,"quota_count":0}',false)
        OR NOT coalesce(d->'movement_summary' @> '{"registered_valid_amount":0,"registered_count":0}',false) THEN
        RAISE EXCEPTION 'QA 17C-A: mes vacio incorrecto.';
    END IF;
    PERFORM set_config('request.jwt.claim.sub',current_setting('ce.qa17c.other'),true);
    PERFORM set_config('request.jwt.claims',json_build_object('sub',current_setting('ce.qa17c.other'),'role','authenticated')::text,true);
    d:=public.cuantoes_escolar_monthly_report(v_a,DATE '2026-03-01');
    IF NOT coalesce(d->'quota_summary' @> '{"applied_amount":450000}',false) THEN RAISE EXCEPTION 'QA 17C-A: operador incorrecto.'; END IF;
    d:=public.cuantoes_escolar_monthly_report(v_b,DATE '2026-03-01');
    IF NOT coalesce(d->'quota_summary' @> '{"applied_amount":999999,"quota_count":1}',false) THEN RAISE EXCEPTION 'QA 17C-A: segundo transporte incorrecto.'; END IF;
END;
$checks$;
RESET ROLE;
-- 1001 cuotas ficticias para comprobar que el JSON no trunca el detalle.
-- Negocio QA que acabamos de verificar vacio; no modifica ningun negocio existente.
DO $volume$
DECLARE v_b uuid:=current_setting('ce.qa17c.empty')::uuid; v_c uuid;
BEGIN
    INSERT INTO escolar.customers(business_id,name,whatsapp)
    VALUES(v_b,'Responsable volumen QA','+595981000000') RETURNING id INTO v_c;
    WITH new_students AS (
        INSERT INTO escolar.students(business_id,customer_id,name)
        SELECT v_b,v_c,'Volumen QA '||g FROM generate_series(1,1001) g RETURNING id
    ), new_contracts AS (
        INSERT INTO escolar.contracts(business_id,student_id,starts_on,ends_on,monthly_fee)
        SELECT v_b,id,DATE '2026-03-01',DATE '2026-03-31',1000 FROM new_students RETURNING id
    )
    INSERT INTO escolar.installments(business_id,contract_id,period,due_on,amount)
    SELECT v_b,id,DATE '2026-03-01',DATE '2026-03-05',1000 FROM new_contracts;
    PERFORM set_config('request.jwt.claim.sub',current_setting('ce.qa17c.actor'),true);
    PERFORM set_config('request.jwt.claims',json_build_object('sub',current_setting('ce.qa17c.actor'),'role','authenticated')::text,true);
END;
$volume$;
SET LOCAL ROLE authenticated;
DO $volume_check$
DECLARE d jsonb;
BEGIN
    d:=public.cuantoes_escolar_monthly_report(current_setting('ce.qa17c.empty')::uuid,DATE '2026-03-01');
    IF jsonb_array_length(d->'installments') IS DISTINCT FROM 1001
       OR NOT coalesce(d->'quota_summary' @> '{"quota_count":1001,"expected_amount":1001000,"pending_amount":1001000}',false) THEN
        RAISE EXCEPTION 'QA 17C-A: detalle o totales de volumen incorrectos.';
    END IF;
END;
$volume_check$;
RESET ROLE;
SELECT set_config('request.jwt.claim.sub','',true),set_config('request.jwt.claims','{"role":"anon"}',true);
SET LOCAL ROLE anon;
DO $anon$
BEGIN
    BEGIN
        PERFORM public.cuantoes_escolar_monthly_report(current_setting('ce.qa17c.a')::uuid,DATE '2026-03-01');
        RAISE EXCEPTION 'QA 17C-A: acceso anon permitido.';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END;
$anon$;
RESET ROLE;
ROLLBACK;
SELECT 'OK: resumen mensual, fechas Paraguay, cuotas, movimientos, anulaciones, revisiones, operador, aislamiento y 1001 cuotas; datos temporales revertidos' AS resultado;
