-- Run after 20261220000300_escolar_alumnos.sql, in SQL Editor as postgres.
-- All fixtures are temporary and rolled back. Uses an existing owner.
BEGIN;
DO $setup$
DECLARE
    v_actor uuid;
    v_allowed uuid;
    v_denied uuid;
BEGIN
    SELECT user_id INTO v_actor FROM escolar.members WHERE role = 'owner' LIMIT 1;
    IF v_actor IS NULL THEN RAISE EXCEPTION 'FALLO: no existe usuario propietario para la prueba'; END IF;
    IF has_function_privilege('anon', 'public.cuantoes_escolar_create_student(uuid,text,text,text,text,bigint,integer,date,date,uuid)', 'EXECUTE')
       OR has_function_privilege('anon', 'public.cuantoes_escolar_list_students(uuid)', 'EXECUTE') THEN
        RAISE EXCEPTION 'FALLO: acceso anonimo a las funciones';
    END IF;
    IF NOT has_function_privilege('authenticated', 'public.cuantoes_escolar_create_student(uuid,text,text,text,text,bigint,integer,date,date,uuid)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.cuantoes_escolar_list_students(uuid)', 'EXECUTE') THEN
        RAISE EXCEPTION 'FALLO: faltan permisos de ejecucion';
    END IF;
    IF has_table_privilege('authenticated', 'escolar.students', 'INSERT')
       OR has_table_privilege('authenticated', 'escolar.customers', 'INSERT')
       OR has_table_privilege('authenticated', 'escolar.contracts', 'INSERT')
       OR has_table_privilege('authenticated', 'escolar.installments', 'INSERT') THEN
        RAISE EXCEPTION 'FALLO: escritura directa habilitada';
    END IF;
    INSERT INTO escolar.businesses(name) VALUES ('QA alumnos permitido') RETURNING id INTO v_allowed;
    INSERT INTO escolar.businesses(name) VALUES ('QA alumnos denegado') RETURNING id INTO v_denied;
    INSERT INTO escolar.members(business_id, user_id, role) VALUES (v_allowed, v_actor, 'owner');
    PERFORM set_config('ce.qa03.allowed', v_allowed::text, true);
    PERFORM set_config('ce.qa03.denied', v_denied::text, true);
    PERFORM set_config('request.jwt.claim.sub', v_actor::text, true);
    PERFORM set_config('request.jwt.claims', json_build_object('sub', v_actor, 'role', 'authenticated')::text, true);
END;
$setup$;

SET LOCAL ROLE authenticated;
DO $test$
DECLARE
    v_allowed uuid := current_setting('ce.qa03.allowed')::uuid;
    v_denied uuid := current_setting('ce.qa03.denied')::uuid;
    v_request uuid := gen_random_uuid();
    v_first uuid;
    v_repeat uuid;
    v_sibling uuid;
    v_guardian uuid;
    r record;
    d record;
BEGIN
    v_first := public.cuantoes_escolar_create_student(v_allowed, 'Alumno QA', 'Colegio QA', 'Responsable QA', '0981 000 000', 300000, 5, '2027-02-01', '2027-11-01', v_request);
    v_repeat := public.cuantoes_escolar_create_student(v_allowed, 'Alumno QA', 'Colegio QA', 'Responsable QA', '0981 000 000', 300000, 5, '2027-02-01', '2027-11-01', v_request);
    IF v_first IS NULL OR v_repeat IS DISTINCT FROM v_first THEN RAISE EXCEPTION 'FALLO: reintento no idempotente'; END IF;
    IF (SELECT count(*) FROM public.cuantoes_escolar_list_students(v_allowed)) <> 1 THEN RAISE EXCEPTION 'FALLO: alumno duplicado'; END IF;
    SELECT * INTO r FROM public.cuantoes_escolar_list_students(v_allowed) WHERE student_id = v_first;
    IF NOT FOUND OR r.installment_count <> 10 OR r.monthly_fee <> 300000
       OR r.customer_whatsapp <> '+595981000000' OR r.ends_on <> DATE '2027-11-30' THEN
        RAISE EXCEPTION 'FALLO: datos de alumno, telefono o cuotas incorrectos';
    END IF;
    v_guardian := r.customer_id;
    SELECT * INTO d FROM public.cuantoes_escolar_dashboard('2027-02-01') WHERE business_id = v_allowed;
    IF NOT FOUND OR d.active_students <> 1 OR d.period_installments <> 1 OR d.expected_amount <> 300000
       OR d.pending_amount <> 300000 OR d.applied_amount <> 0 THEN
        RAISE EXCEPTION 'FALLO: dashboard no refleja el alumno';
    END IF;
    v_sibling := public.cuantoes_escolar_create_student(v_allowed, 'Hermano QA', NULL, 'Responsable QA', '+595 981 000 000', 350000, 5, '2027-02-01', '2027-11-01', gen_random_uuid());
    SELECT * INTO r FROM public.cuantoes_escolar_list_students(v_allowed) WHERE student_id = v_sibling;
    IF NOT FOUND OR r.customer_id IS DISTINCT FROM v_guardian THEN RAISE EXCEPTION 'FALLO: responsable no reutilizado'; END IF;
    BEGIN
        PERFORM public.cuantoes_escolar_create_student(v_allowed, 'Invalido QA', NULL, 'Responsable QA', '0981000000', 300000, 5, '2027-11-01', '2027-02-01', gen_random_uuid());
        RAISE EXCEPTION 'FALLO: periodo invalido aceptado';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    BEGIN
        PERFORM public.cuantoes_escolar_create_student(v_allowed, 'Invalido QA', NULL, 'Responsable QA', '123', 300000, 5, '2027-02-01', '2027-11-01', gen_random_uuid());
        RAISE EXCEPTION 'FALLO: telefono invalido aceptado';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    BEGIN
        PERFORM public.cuantoes_escolar_create_student(v_denied, 'No autorizado QA', NULL, 'Responsable QA', '0981000000', 300000, 5, '2027-02-01', '2027-11-01', gen_random_uuid());
        RAISE EXCEPTION 'FALLO: escritura en otro transporte';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM 1 FROM public.cuantoes_escolar_list_students(v_denied);
        RAISE EXCEPTION 'FALLO: lectura de otro transporte';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    IF (SELECT count(*) FROM public.cuantoes_escolar_list_students(v_allowed)) <> 2 THEN RAISE EXCEPTION 'FALLO: altas invalidas dejaron filas'; END IF;
    PERFORM set_config('request.jwt.claim.sub', gen_random_uuid()::text, true);
    PERFORM set_config('request.jwt.claims', '{}', true);
    BEGIN
        PERFORM 1 FROM public.cuantoes_escolar_list_students(v_allowed);
        RAISE EXCEPTION 'FALLO: acceso sin membresia';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$test$;

RESET ROLE;
DO $check$
DECLARE
    v_allowed uuid := current_setting('ce.qa03.allowed')::uuid;
    v_denied uuid := current_setting('ce.qa03.denied')::uuid;
BEGIN
    IF (SELECT count(*) FROM escolar.customers WHERE business_id = v_allowed) <> 1
       OR (SELECT count(*) FROM escolar.students WHERE business_id = v_allowed) <> 2
       OR (SELECT count(*) FROM escolar.contracts WHERE business_id = v_allowed) <> 2
       OR (SELECT count(*) FROM escolar.installments WHERE business_id = v_allowed) <> 20
       OR (SELECT sum(amount) FROM escolar.installments WHERE business_id = v_allowed) <> 6500000
       OR (SELECT count(*) FROM escolar.audit_log WHERE business_id = v_allowed AND event = 'student_created') <> 2 THEN
        RAISE EXCEPTION 'FALLO: cantidades, importes o auditoria incorrectos';
    END IF;
    IF EXISTS (SELECT 1 FROM escolar.installments WHERE business_id = v_allowed AND (due_on <> period + 4 OR period NOT BETWEEN DATE '2027-02-01' AND DATE '2027-11-01')) THEN
        RAISE EXCEPTION 'FALLO: fechas de vencimiento incorrectas';
    END IF;
    IF EXISTS (SELECT 1 FROM escolar.students WHERE business_id = v_denied)
       OR EXISTS (SELECT 1 FROM escolar.customers WHERE business_id = v_denied) THEN
        RAISE EXCEPTION 'FALLO: datos creados en transporte no autorizado';
    END IF;
    RAISE NOTICE 'OK: cuotas, reintentos, responsables, permisos, auditoria y dashboard';
END;
$check$;
ROLLBACK;
SELECT 'OK: alta de alumnos, cuotas y aislamiento; datos temporales revertidos' AS resultado;
