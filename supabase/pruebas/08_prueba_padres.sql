-- CuantoEs Escolar / QA 05A. Run entire file in SQL Editor as postgres.
-- All fixtures are new, and the final ROLLBACK removes them.
BEGIN;
DO $setup$
DECLARE v_actor uuid; v_allowed uuid; v_denied uuid; v_other_customer uuid; v_other_student uuid; v_contract uuid; v_other_quota uuid; v_sig text; v_table text;
BEGIN
    SELECT m.user_id INTO v_actor FROM escolar.members m WHERE m.role='owner' LIMIT 1;
    IF v_actor IS NULL THEN RAISE EXCEPTION 'FALLO: falta un propietario de prueba'; END IF;
    FOREACH v_table IN ARRAY ARRAY['escolar.parent_access','escolar.review_requests'] LOOP
        IF NOT EXISTS (SELECT 1 FROM pg_class WHERE oid = v_table::regclass AND relrowsecurity) THEN
            RAISE EXCEPTION 'FALLO: RLS no activo: %',v_table;
        END IF;
        IF has_any_column_privilege('anon',v_table,'SELECT,INSERT,UPDATE') OR has_table_privilege('anon',v_table,'DELETE')
           OR has_any_column_privilege('authenticated',v_table,'SELECT,INSERT,UPDATE') OR has_table_privilege('authenticated',v_table,'DELETE') THEN
            RAISE EXCEPTION 'FALLO: acceso directo a tabla privada: %',v_table;
        END IF;
    END LOOP;
    FOREACH v_sig IN ARRAY ARRAY[
        'public.cuantoes_escolar_issue_parent_invite(uuid,uuid)',
        'public.cuantoes_escolar_revoke_parent_access(uuid,uuid)',
        'public.cuantoes_escolar_parent_access_status(uuid,uuid)',
        'public.cuantoes_escolar_list_reviews(uuid,text)',
        'public.cuantoes_escolar_resolve_review(uuid,uuid,text,text)',
        'public.cuantoes_escolar_record_payment(uuid,uuid,bigint,text,uuid)',
        'public.cuantoes_escolar_void_payment(uuid,uuid,text)'
    ] LOOP
        IF has_function_privilege('anon',v_sig,'EXECUTE') OR NOT has_function_privilege('authenticated',v_sig,'EXECUTE') THEN
            RAISE EXCEPTION 'FALLO: permisos de funcion de transportista: %',v_sig;
        END IF;
    END LOOP;
    FOREACH v_sig IN ARRAY ARRAY[
        'public.cuantoes_escolar_redeem_parent_invite(text,text)',
        'public.cuantoes_escolar_parent_card(text,integer)',
        'public.cuantoes_escolar_parent_request_review(text,uuid,text,bigint,text,uuid)'
    ] LOOP
        IF NOT has_function_privilege('anon',v_sig,'EXECUTE') THEN
            RAISE EXCEPTION 'FALLO: falta acceso a RPC de padre: %',v_sig;
        END IF;
    END LOOP;
    IF has_function_privilege('anon','escolar.require_parent_session(text,boolean)','EXECUTE')
       OR has_function_privilege('authenticated','escolar.require_parent_session(text,boolean)','EXECUTE') THEN
        RAISE EXCEPTION 'FALLO: acceso directo a funcion interna';
    END IF;
    INSERT INTO escolar.businesses(name) VALUES ('QA padres permitido') RETURNING id INTO v_allowed;
    INSERT INTO escolar.businesses(name) VALUES ('QA padres ajeno') RETURNING id INTO v_denied;
    INSERT INTO escolar.members(business_id,user_id,role) VALUES (v_allowed,v_actor,'owner');
    INSERT INTO escolar.customers(business_id,name,whatsapp) VALUES(v_denied,'QA ajeno','+595981000099') RETURNING id INTO v_other_customer;
    INSERT INTO escolar.students(business_id,customer_id,name) VALUES(v_denied,v_other_customer,'Alumno ajeno QA') RETURNING id INTO v_other_student;
    INSERT INTO escolar.contracts(business_id,student_id,starts_on,ends_on,monthly_fee) VALUES(v_denied,v_other_student,'2027-02-01','2027-02-28',300000) RETURNING id INTO v_contract;
    INSERT INTO escolar.installments(business_id,contract_id,period,due_on,amount) VALUES(v_denied,v_contract,'2027-02-01','2027-02-05',300000) RETURNING id INTO v_other_quota;
    PERFORM set_config('ce.qa05.actor',v_actor::text,true);
    PERFORM set_config('ce.qa05.allowed',v_allowed::text,true);
    PERFORM set_config('ce.qa05.denied',v_denied::text,true);
    PERFORM set_config('ce.qa05.other_student',v_other_student::text,true);
    PERFORM set_config('ce.qa05.other_quota',v_other_quota::text,true);
    PERFORM set_config('request.jwt.claim.sub',v_actor::text,true);
    PERFORM set_config('request.jwt.claims',json_build_object('sub',v_actor,'role','authenticated')::text,true);
END;
$setup$;
SET LOCAL ROLE authenticated;
DO $staff$
DECLARE
    v_business uuid := current_setting('ce.qa05.allowed')::uuid;
    v_student uuid; v_sibling uuid; v_quota uuid; v_sibling_quota uuid;
    v_old text; v_invite text; v_expired text; v_payment uuid; v_status record;
BEGIN
    v_student := public.cuantoes_escolar_create_student(v_business,'Alumno principal QA','Colegio QA','Responsable QA','0981000098',300000,5,'2027-02-01','2027-11-01',gen_random_uuid());
    v_sibling := public.cuantoes_escolar_create_student(v_business,'Hermano QA','Colegio QA','Responsable QA','0981000098',300000,5,'2027-02-01','2027-11-01',gen_random_uuid());
    SELECT i.installment_id INTO STRICT v_quota FROM public.cuantoes_escolar_list_installments(v_business,'2027-02-01') i WHERE i.student_id=v_student;
    SELECT i.installment_id INTO STRICT v_sibling_quota FROM public.cuantoes_escolar_list_installments(v_business,'2027-02-01') i WHERE i.student_id=v_sibling;
    v_payment := public.cuantoes_escolar_record_payment(v_business,v_quota,100000,'transfer',gen_random_uuid());
    PERFORM public.cuantoes_escolar_void_payment(v_business,public.cuantoes_escolar_record_payment(v_business,v_quota,200000,'cash',gen_random_uuid()),'Anulacion QA');
    SELECT invitation_token INTO STRICT v_old FROM public.cuantoes_escolar_issue_parent_invite(v_business,v_student);
    SELECT invitation_token INTO STRICT v_invite FROM public.cuantoes_escolar_issue_parent_invite(v_business,v_student);
    SELECT invitation_token INTO STRICT v_expired FROM public.cuantoes_escolar_issue_parent_invite(v_business,v_sibling);
    SELECT * INTO STRICT v_status FROM public.cuantoes_escolar_parent_access_status(v_business,v_student);
    IF v_status.pending_invitation IS DISTINCT FROM true OR v_status.active_sessions <> 0 THEN RAISE EXCEPTION 'FALLO: estado inicial de acceso'; END IF;
    BEGIN
        PERFORM public.cuantoes_escolar_issue_parent_invite(current_setting('ce.qa05.denied')::uuid,current_setting('ce.qa05.other_student')::uuid);
        RAISE EXCEPTION 'FALLO: invitacion para otro negocio';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_issue_parent_invite(v_business,current_setting('ce.qa05.other_student')::uuid);
        RAISE EXCEPTION 'FALLO: invitacion cruzada';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    PERFORM set_config('ce.qa05.student',v_student::text,true);
    PERFORM set_config('ce.qa05.quota',v_quota::text,true);
    PERFORM set_config('ce.qa05.sibling_quota',v_sibling_quota::text,true);
    PERFORM set_config('ce.qa05.old_invite',v_old,true);
    PERFORM set_config('ce.qa05.invite',v_invite,true);
    PERFORM set_config('ce.qa05.expired_invite',v_expired,true);
END;
$staff$;
RESET ROLE;
-- Expire the sibling's invitation, without changing any real data.
UPDATE escolar.parent_access SET invitation_expires_at=now()-interval '1 second'
WHERE invitation_hash=escolar.parent_token_hash(current_setting('ce.qa05.expired_invite'));
SELECT set_config('request.jwt.claim.sub','',true),set_config('request.jwt.claims','{"role":"anon"}',true);
SET LOCAL ROLE anon;
DO $parent$
DECLARE
    v_invite text := current_setting('ce.qa05.invite');
    v_token text := replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','');
    v_other_token text := replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','');
    v_quota uuid := current_setting('ce.qa05.quota')::uuid;
    v_request uuid := gen_random_uuid(); v_review uuid; v_expiry timestamptz; v_card jsonb; v_feb jsonb; v_bad uuid;
BEGIN
    BEGIN
        PERFORM public.cuantoes_escolar_redeem_parent_invite(current_setting('ce.qa05.old_invite'),v_other_token);
        RAISE EXCEPTION 'FALLO: invitacion reemplazada aceptada';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_redeem_parent_invite(current_setting('ce.qa05.expired_invite'),v_other_token);
        RAISE EXCEPTION 'FALLO: invitacion vencida aceptada';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_parent_card(v_other_token,2027);
        RAISE EXCEPTION 'FALLO: token desconocido aceptado';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    v_expiry := public.cuantoes_escolar_redeem_parent_invite(v_invite,v_token);
    IF v_expiry <= now() OR public.cuantoes_escolar_redeem_parent_invite(v_invite,v_token) IS DISTINCT FROM v_expiry THEN
        RAISE EXCEPTION 'FALLO: activacion o reintento de acceso';
    END IF;
    BEGIN
        PERFORM public.cuantoes_escolar_redeem_parent_invite(v_invite,v_other_token);
        RAISE EXCEPTION 'FALLO: invitacion usada por otro dispositivo';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_parent_card(v_invite,2027);
        RAISE EXCEPTION 'FALLO: invitacion usada como sesion';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    v_card := public.cuantoes_escolar_parent_card(v_token,2027);
    v_feb := v_card->'installments'->0;
    IF v_card->>'student_name' IS DISTINCT FROM 'Alumno principal QA'
       OR jsonb_array_length(v_card->'installments') IS DISTINCT FROM 10
       OR (v_feb->>'installment_id')::uuid IS DISTINCT FROM v_quota
       OR (v_feb->>'applied_amount')::bigint IS DISTINCT FROM 100000::bigint
       OR (v_feb->>'pending_amount')::bigint IS DISTINCT FROM 200000::bigint
       OR v_feb->>'payment_status' IS DISTINCT FROM 'partial'
       OR jsonb_array_length(v_feb->'payments') IS DISTINCT FROM 2 THEN
        RAISE EXCEPTION 'FALLO: tarjeta o saldo incorrecto';
    END IF;
    FOREACH v_bad IN ARRAY ARRAY[current_setting('ce.qa05.sibling_quota')::uuid,current_setting('ce.qa05.other_quota')::uuid] LOOP
        BEGIN
            PERFORM public.cuantoes_escolar_parent_request_review(v_token,v_bad,'missing_payment',200000,'QA',gen_random_uuid());
            RAISE EXCEPTION 'FALLO: solicitud de cuota ajena aceptada';
        EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    END LOOP;
    BEGIN
        PERFORM public.cuantoes_escolar_parent_request_review(v_token,v_quota,'missing_payment',0,'QA',gen_random_uuid());
        RAISE EXCEPTION 'FALLO: importe cero aceptado';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    v_review := public.cuantoes_escolar_parent_request_review(v_token,v_quota,'missing_payment',200000,'Transferencia de prueba',v_request);
    IF public.cuantoes_escolar_parent_request_review(v_token,v_quota,'missing_payment',200000,'Transferencia de prueba',v_request) IS DISTINCT FROM v_review THEN
        RAISE EXCEPTION 'FALLO: reintento duplicado';
    END IF;
    BEGIN
        PERFORM public.cuantoes_escolar_parent_request_review(v_token,v_quota,'other',NULL,'Otra solicitud',gen_random_uuid());
        RAISE EXCEPTION 'FALLO: dos solicitudes pendientes para la misma cuota';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    v_feb := public.cuantoes_escolar_parent_card(v_token,2027)->'installments'->0;
    IF (v_feb->>'pending_amount')::bigint IS DISTINCT FROM 200000::bigint
       OR (v_feb->'reviews'->0->>'status') IS DISTINCT FROM 'pending'
       OR (v_feb->'reviews'->0->>'review_id')::uuid IS DISTINCT FROM v_review THEN
        RAISE EXCEPTION 'FALLO: la solicitud modifico saldo o no aparece';
    END IF;
    PERFORM set_config('ce.qa05.token',v_token,true);
    PERFORM set_config('ce.qa05.review',v_review::text,true);
END;
$parent$;
RESET ROLE;
SELECT set_config('request.jwt.claim.sub',current_setting('ce.qa05.actor'),true),
       set_config('request.jwt.claims',json_build_object('sub',current_setting('ce.qa05.actor'),'role','authenticated')::text,true);
SET LOCAL ROLE authenticated;
DO $answer$
DECLARE v_business uuid := current_setting('ce.qa05.allowed')::uuid;
    v_review uuid := current_setting('ce.qa05.review')::uuid; v_row record; v_status record; v_quota uuid := current_setting('ce.qa05.quota')::uuid;
BEGIN
    SELECT * INTO STRICT v_status FROM public.cuantoes_escolar_parent_access_status(v_business,current_setting('ce.qa05.student')::uuid);
    IF v_status.active_sessions <> 1 OR v_status.pending_invitation IS DISTINCT FROM false THEN RAISE EXCEPTION 'FALLO: estado de sesion'; END IF;
    SELECT * INTO STRICT v_row FROM public.cuantoes_escolar_list_reviews(v_business,'pending');
    IF v_row.review_id IS DISTINCT FROM v_review OR v_row.reported_amount IS DISTINCT FROM 200000::bigint THEN RAISE EXCEPTION 'FALLO: bandeja de solicitudes'; END IF;
    BEGIN
        PERFORM public.cuantoes_escolar_resolve_review(current_setting('ce.qa05.denied')::uuid,v_review,'resolved','No autorizado');
        RAISE EXCEPTION 'FALLO: respuesta desde negocio ajeno';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    PERFORM public.cuantoes_escolar_resolve_review(v_business,v_review,'not_verified','Todavia no se acredita el pago.');
    IF EXISTS(SELECT 1 FROM public.cuantoes_escolar_list_reviews(v_business,'pending')) THEN RAISE EXCEPTION 'FALLO: solicitud sigue pendiente'; END IF;
    SELECT * INTO STRICT v_row FROM public.cuantoes_escolar_list_installments(v_business,'2027-02-01') i WHERE i.installment_id=v_quota;
    IF v_row.pending_amount IS DISTINCT FROM 200000::bigint THEN RAISE EXCEPTION 'FALLO: responder altero el saldo'; END IF;
END;
$answer$;
RESET ROLE;
SELECT set_config('request.jwt.claim.sub','',true),set_config('request.jwt.claims','{"role":"anon"}',true);
SET LOCAL ROLE anon;
DO $read_answer$
DECLARE v_feb jsonb; v_next_review uuid;
BEGIN
    v_feb := public.cuantoes_escolar_parent_card(current_setting('ce.qa05.token'),2027)->'installments'->0;
    IF v_feb->'reviews'->0->>'status' IS DISTINCT FROM 'not_verified'
       OR v_feb->'reviews'->0->>'response' IS DISTINCT FROM 'Todavia no se acredita el pago.'
       OR (v_feb->>'pending_amount')::bigint IS DISTINCT FROM 200000::bigint THEN
        RAISE EXCEPTION 'FALLO: respuesta o saldo en tarjeta';
    END IF;
    v_next_review := public.cuantoes_escolar_parent_request_review(current_setting('ce.qa05.token'),
        current_setting('ce.qa05.quota')::uuid,'missing_payment',200000,'Pago acreditado QA',gen_random_uuid());
    PERFORM set_config('ce.qa05.next_review',v_next_review::text,true);
END;
$read_answer$;
RESET ROLE;
SELECT set_config('request.jwt.claim.sub',current_setting('ce.qa05.actor'),true),
       set_config('request.jwt.claims',json_build_object('sub',current_setting('ce.qa05.actor'),'role','authenticated')::text,true);
SET LOCAL ROLE authenticated;
DO $confirmed_payment$
DECLARE v_business uuid := current_setting('ce.qa05.allowed')::uuid;
BEGIN
    PERFORM public.cuantoes_escolar_record_payment(v_business,current_setting('ce.qa05.quota')::uuid,200000,'transfer',gen_random_uuid());
    PERFORM public.cuantoes_escolar_resolve_review(v_business,current_setting('ce.qa05.next_review')::uuid,'resolved','Pago verificado y registrado.');
END;
$confirmed_payment$;
RESET ROLE;
SELECT set_config('request.jwt.claim.sub','',true),set_config('request.jwt.claims','{"role":"anon"}',true);
SET LOCAL ROLE anon;
DO $paid_card$
DECLARE v_feb jsonb;
BEGIN
    v_feb := public.cuantoes_escolar_parent_card(current_setting('ce.qa05.token'),2027)->'installments'->0;
    IF (v_feb->>'applied_amount')::bigint IS DISTINCT FROM 300000::bigint
       OR (v_feb->>'pending_amount')::bigint IS DISTINCT FROM 0::bigint
       OR v_feb->>'payment_status' IS DISTINCT FROM 'paid'
       OR NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_feb->'reviews') AS r(item)
           WHERE r.item->>'review_id'=current_setting('ce.qa05.next_review') AND r.item->>'status'='resolved') THEN
        RAISE EXCEPTION 'FALLO: pago confirmado no reflejado en tarjeta';
    END IF;
END;
$paid_card$;
RESET ROLE;
SELECT set_config('request.jwt.claim.sub',current_setting('ce.qa05.actor'),true),
       set_config('request.jwt.claims',json_build_object('sub',current_setting('ce.qa05.actor'),'role','authenticated')::text,true);
SET LOCAL ROLE authenticated;
DO $revoke$
DECLARE v_count integer;
BEGIN
    v_count := public.cuantoes_escolar_revoke_parent_access(current_setting('ce.qa05.allowed')::uuid,current_setting('ce.qa05.student')::uuid);
    IF v_count <> 1 THEN RAISE EXCEPTION 'FALLO: revocacion de acceso'; END IF;
END;
$revoke$;
RESET ROLE;
SELECT set_config('request.jwt.claim.sub','',true),set_config('request.jwt.claims','{"role":"anon"}',true);
SET LOCAL ROLE anon;
DO $check_revoked$
BEGIN
    BEGIN
        PERFORM public.cuantoes_escolar_parent_card(current_setting('ce.qa05.token'),2027);
        RAISE EXCEPTION 'FALLO: sesion revocada sigue activa';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_parent_request_review(current_setting('ce.qa05.token'),current_setting('ce.qa05.quota')::uuid,'other',NULL,'Prueba revocada',gen_random_uuid());
        RAISE EXCEPTION 'FALLO: sesion revocada permite solicitudes';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END;
$check_revoked$;
RESET ROLE;
ROLLBACK;
SELECT 'OK: invitaciones, tarjeta, solicitudes y aislamiento; datos temporales revertidos' AS resultado;
