-- CuantoEs Escolar / QA 10A. Run complete file as postgres after 10A.
-- New temporary businesses only; all fixture changes are rolled back.
BEGIN;
DO $setup$
DECLARE v_actor uuid; a uuid; b uuid; c uuid; v_role text; v_sig text;
BEGIN
    SELECT m.user_id INTO v_actor FROM escolar.members m WHERE m.role='owner' LIMIT 1;
    IF v_actor IS NULL THEN RAISE EXCEPTION 'FALLO: falta un propietario de prueba'; END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_class WHERE oid='escolar.business_profiles'::regclass AND relrowsecurity) THEN
        RAISE EXCEPTION 'FALLO: falta RLS en perfil';
    END IF;
    FOREACH v_role IN ARRAY ARRAY['anon','authenticated'] LOOP
        IF has_any_column_privilege(v_role,'escolar.business_profiles','SELECT,INSERT,UPDATE,REFERENCES')
           OR has_table_privilege(v_role,'escolar.business_profiles','DELETE,TRUNCATE,TRIGGER')
           OR has_any_column_privilege(v_role,'escolar.businesses','INSERT,UPDATE')
           OR has_table_privilege(v_role,'escolar.businesses','DELETE,TRUNCATE')
           OR has_function_privilege(v_role,'escolar.business_profile_json(uuid)','EXECUTE') THEN
            RAISE EXCEPTION 'FALLO: permisos directos para %',v_role;
        END IF;
    END LOOP;
    FOREACH v_sig IN ARRAY ARRAY[
        'public.cuantoes_escolar_get_business_profile(uuid)',
        'public.cuantoes_escolar_update_business_profile(uuid,text,text,text,text,text,text,text)'
    ] LOOP
        IF has_function_privilege('anon',v_sig,'EXECUTE') OR NOT has_function_privilege('authenticated',v_sig,'EXECUTE') THEN
            RAISE EXCEPTION 'FALLO: permisos RPC %',v_sig;
        END IF;
    END LOOP;
    IF NOT has_function_privilege('anon','public.cuantoes_escolar_parent_card(text,integer)','EXECUTE')
       OR has_function_privilege('authenticated','public.cuantoes_escolar_parent_card(text,integer)','EXECUTE') THEN
        RAISE EXCEPTION 'FALLO: permisos de tarjeta familiar';
    END IF;
    INSERT INTO escolar.businesses(name) VALUES('QA 10 A') RETURNING id INTO a;
    INSERT INTO escolar.businesses(name) VALUES('QA 10 B') RETURNING id INTO b;
    INSERT INTO escolar.businesses(name) VALUES('QA 10 ajeno') RETURNING id INTO c;
    INSERT INTO escolar.members(business_id,user_id,role) VALUES(a,v_actor,'owner'),(b,v_actor,'operator');
    -- Different optional payment details for the second tenant, created as postgres.
    INSERT INTO escolar.business_profiles(business_id,whatsapp,bank_name,account_holder,payment_alias)
    VALUES(b,'+595981000082','Banco QA B','Titular QA B','ALIAS-QA-B'),
          (c,'+595981000083','Banco QA C','Titular QA C','ALIAS-QA-C');
    PERFORM set_config('ce.qa10.actor',v_actor::text,true);
    PERFORM set_config('ce.qa10.a',a::text,true);
    PERFORM set_config('ce.qa10.b',b::text,true);
    PERFORM set_config('ce.qa10.c',c::text,true);
    PERFORM set_config('request.jwt.claim.sub',v_actor::text,true);
    PERFORM set_config('request.jwt.claims',json_build_object('sub',v_actor,'role','authenticated')::text,true);
END;
$setup$;
SET LOCAL ROLE authenticated;
DO $staff$
DECLARE a uuid:=current_setting('ce.qa10.a')::uuid; b uuid:=current_setting('ce.qa10.b')::uuid; c uuid:=current_setting('ce.qa10.c')::uuid;
    v_profile jsonb; v_saved jsonb; v_student_a uuid; v_student_b uuid; v_quota uuid; v_inv_a text; v_inv_b text;
BEGIN
    v_profile:=public.cuantoes_escolar_get_business_profile(a);
    IF v_profile IS DISTINCT FROM jsonb_build_object('business_name','QA 10 A','whatsapp',NULL,'bank_name',NULL,
        'account_holder',NULL,'account_number',NULL,'payment_alias',NULL,'payment_instructions',NULL) THEN
        RAISE EXCEPTION 'FALLO: perfil inicial no esta vacio';
    END IF;
    v_saved:=public.cuantoes_escolar_update_business_profile(a,' QA 10 A actualizado ','0981 000 081','Banco QA A','Titular QA A',
        '000123','ALIAS-QA-A','Instrucciones QA A');
    IF v_saved IS DISTINCT FROM jsonb_build_object('business_name','QA 10 A actualizado','whatsapp','+595981000081','bank_name','Banco QA A',
        'account_holder','Titular QA A','account_number','000123','payment_alias','ALIAS-QA-A','payment_instructions','Instrucciones QA A')
       OR public.cuantoes_escolar_get_business_profile(a) IS DISTINCT FROM v_saved THEN
        RAISE EXCEPTION 'FALLO: guardado, lectura o normalizacion';
    END IF;
    -- Same normalized payload is a no-op, including audit.
    IF public.cuantoes_escolar_update_business_profile(a,'QA 10 A actualizado','+595981000081','Banco QA A','Titular QA A',
        '000123','ALIAS-QA-A','Instrucciones QA A') IS DISTINCT FROM v_saved THEN RAISE EXCEPTION 'FALLO: reintento'; END IF;
    IF NOT EXISTS (SELECT 1 FROM public.cuantoes_escolar_dashboard(DATE '2027-02-01') WHERE business_id=a AND business_name='QA 10 A actualizado') THEN
        RAISE EXCEPTION 'FALLO: nombre comercial no actualizado en dashboard';
    END IF;
    IF public.cuantoes_escolar_get_business_profile(b)->>'payment_alias' IS DISTINCT FROM 'ALIAS-QA-B' THEN
        RAISE EXCEPTION 'FALLO: operador no puede consultar su perfil';
    END IF;
    BEGIN
        PERFORM public.cuantoes_escolar_update_business_profile(b,'No permitido',NULL,NULL,NULL,NULL,NULL,NULL);
        RAISE EXCEPTION 'FALLO: operador pudo editar';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_get_business_profile(c);
        RAISE EXCEPTION 'FALLO: lectura de otro transporte';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_update_business_profile(c,'No permitido',NULL,NULL,NULL,NULL,NULL,NULL);
        RAISE EXCEPTION 'FALLO: escritura de otro transporte';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_update_business_profile(a,'QA invalido','123',NULL,NULL,NULL,NULL,NULL);
        RAISE EXCEPTION 'FALLO: telefono invalido aceptado';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_update_business_profile(a,'QA invalido',NULL,'Banco',NULL,NULL,'ALIAS',NULL);
        RAISE EXCEPTION 'FALLO: alias sin titular aceptado';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_update_business_profile(a,'QA invalido',NULL,NULL,'Titular','0001',NULL,NULL);
        RAISE EXCEPTION 'FALLO: cuenta sin banco aceptada';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_update_business_profile(a,'QA invalido',NULL,NULL,NULL,NULL,NULL,repeat('x',501));
        RAISE EXCEPTION 'FALLO: instrucciones exceden limite';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    IF public.cuantoes_escolar_get_business_profile(a) IS DISTINCT FROM v_saved THEN RAISE EXCEPTION 'FALLO: perfil alterado por intento rechazado'; END IF;
    -- Exercise the existing payment and parent flows, not direct writes to their records.
    v_student_a:=public.cuantoes_escolar_create_student(a,'Alumno QA A','Colegio QA','Responsable QA A','0981000091',300000,5,DATE '2027-02-01',DATE '2027-03-01',gen_random_uuid());
    v_student_b:=public.cuantoes_escolar_create_student(b,'Alumno QA B','Colegio QA','Responsable QA B','0981000092',350000,5,DATE '2027-02-01',DATE '2027-03-01',gen_random_uuid());
    SELECT installment_id INTO STRICT v_quota FROM public.cuantoes_escolar_list_installments(a,DATE '2027-02-01') WHERE student_id=v_student_a;
    PERFORM public.cuantoes_escolar_record_payment(a,v_quota,100000,'transfer',gen_random_uuid());
    SELECT invitation_token INTO STRICT v_inv_a FROM public.cuantoes_escolar_issue_parent_invite(a,v_student_a);
    SELECT invitation_token INTO STRICT v_inv_b FROM public.cuantoes_escolar_issue_parent_invite(b,v_student_b);
    PERFORM set_config('ce.qa10.student_a',v_student_a::text,true);
    PERFORM set_config('ce.qa10.inv_a',v_inv_a,true);
    PERFORM set_config('ce.qa10.inv_b',v_inv_b,true);
END;
$staff$;
RESET ROLE;
DO $anon_context$
BEGIN
    PERFORM set_config('request.jwt.claim.sub','',true);
    PERFORM set_config('request.jwt.claims','{"role":"anon"}',true);
END;
$anon_context$;
SET LOCAL ROLE anon;
DO $parents$
DECLARE a text:=replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','');
    b text:=replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','');
    v_card jsonb; v_quota jsonb;
BEGIN
    BEGIN
        PERFORM public.cuantoes_escolar_get_business_profile(current_setting('ce.qa10.a')::uuid);
        RAISE EXCEPTION 'FALLO: anon pudo consultar perfil por ID';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_update_business_profile(current_setting('ce.qa10.a')::uuid,'No permitido',NULL,NULL,NULL,NULL,NULL,NULL);
        RAISE EXCEPTION 'FALLO: anon pudo editar perfil';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_parent_card(repeat('0',64),2027);
        RAISE EXCEPTION 'FALLO: tarjeta accesible con sesion invalida';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_parent_card(current_setting('ce.qa10.inv_a'),2027);
        RAISE EXCEPTION 'FALLO: invitacion aceptada como sesion';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    PERFORM public.cuantoes_escolar_redeem_parent_invite(current_setting('ce.qa10.inv_a'),a);
    PERFORM public.cuantoes_escolar_redeem_parent_invite(current_setting('ce.qa10.inv_b'),b);
    v_card:=public.cuantoes_escolar_parent_card(a,2027);
    IF v_card->>'student_name' IS DISTINCT FROM 'Alumno QA A' OR v_card->>'business_name' IS DISTINCT FROM 'QA 10 A actualizado'
       OR v_card->'business_profile' IS DISTINCT FROM jsonb_build_object('whatsapp','+595981000081','bank_name','Banco QA A',
          'account_holder','Titular QA A','account_number','000123','payment_alias','ALIAS-QA-A','payment_instructions','Instrucciones QA A') THEN
        RAISE EXCEPTION 'FALLO: tarjeta A o datos privados incorrectos';
    END IF;
    SELECT value INTO STRICT v_quota FROM jsonb_array_elements(v_card->'installments') WHERE value->>'period'='2027-02-01';
    IF jsonb_array_length(v_card->'installments') IS DISTINCT FROM 2 OR (v_quota->>'expected_amount')::bigint IS DISTINCT FROM 300000::bigint
       OR (v_quota->>'applied_amount')::bigint IS DISTINCT FROM 100000::bigint OR (v_quota->>'pending_amount')::bigint IS DISTINCT FROM 200000::bigint
       OR v_quota->>'payment_status' IS DISTINCT FROM 'partial' OR jsonb_array_length(v_quota->'payments') IS DISTINCT FROM 1
       OR v_quota->'reviews' IS DISTINCT FROM '[]'::jsonb THEN RAISE EXCEPTION 'FALLO: regresion de tarjeta o saldo'; END IF;
    v_card:=public.cuantoes_escolar_parent_card(b,2027);
    IF v_card->>'student_name' IS DISTINCT FROM 'Alumno QA B' OR v_card->>'business_name' IS DISTINCT FROM 'QA 10 B'
       OR v_card->'business_profile' IS DISTINCT FROM jsonb_build_object('whatsapp','+595981000082','bank_name','Banco QA B',
           'account_holder','Titular QA B','account_number',NULL,'payment_alias','ALIAS-QA-B','payment_instructions',NULL) THEN
        RAISE EXCEPTION 'FALLO: aislamiento de datos de pago entre tarjetas';
    END IF;
    PERFORM set_config('ce.qa10.session_a',a,true);
    PERFORM set_config('ce.qa10.session_b',b,true);
END;
$parents$;
RESET ROLE;
DO $staff_context$
BEGIN
    PERFORM set_config('request.jwt.claim.sub',current_setting('ce.qa10.actor'),true);
    PERFORM set_config('request.jwt.claims',json_build_object('sub',current_setting('ce.qa10.actor'),'role','authenticated')::text,true);
END;
$staff_context$;
SET LOCAL ROLE authenticated;
DO $clear$
DECLARE a uuid:=current_setting('ce.qa10.a')::uuid; v_profile jsonb;
BEGIN
    v_profile:=public.cuantoes_escolar_update_business_profile(a,'QA 10 A actualizado','',NULL,NULL,NULL,' ','');
    IF v_profile IS DISTINCT FROM jsonb_build_object('business_name','QA 10 A actualizado','whatsapp',NULL,'bank_name',NULL,
        'account_holder',NULL,'account_number',NULL,'payment_alias',NULL,'payment_instructions',NULL) THEN
        RAISE EXCEPTION 'FALLO: no se pudieron limpiar los campos opcionales';
    END IF;
END;
$clear$;
RESET ROLE;
DO $anon_context2$
BEGIN
    PERFORM set_config('request.jwt.claim.sub','',true);
    PERFORM set_config('request.jwt.claims','{"role":"anon"}',true);
END;
$anon_context2$;
SET LOCAL ROLE anon;
DO $refresh$
DECLARE v_card jsonb;
BEGIN
    v_card:=public.cuantoes_escolar_parent_card(current_setting('ce.qa10.session_a'),2027);
    IF v_card->'business_profile' IS DISTINCT FROM jsonb_build_object('whatsapp',NULL,'bank_name',NULL,'account_holder',NULL,
        'account_number',NULL,'payment_alias',NULL,'payment_instructions',NULL) THEN
        RAISE EXCEPTION 'FALLO: tarjeta conserva datos retirados';
    END IF;
END;
$refresh$;
RESET ROLE;
DO $revoke_context$
BEGIN
    PERFORM set_config('request.jwt.claim.sub',current_setting('ce.qa10.actor'),true);
    PERFORM set_config('request.jwt.claims',json_build_object('sub',current_setting('ce.qa10.actor'),'role','authenticated')::text,true);
END;
$revoke_context$;
SET LOCAL ROLE authenticated;
DO $revoke$
BEGIN
    PERFORM public.cuantoes_escolar_revoke_parent_access(current_setting('ce.qa10.a')::uuid,current_setting('ce.qa10.student_a')::uuid);
END;
$revoke$;
RESET ROLE;
-- Expire only the temporary second tenant's session.
UPDATE escolar.parent_access SET session_expires_at=now()-interval '1 day'
WHERE business_id=current_setting('ce.qa10.b')::uuid AND session_hash=escolar.parent_token_hash(current_setting('ce.qa10.session_b'));
DO $anon_context3$
BEGIN
    PERFORM set_config('request.jwt.claim.sub','',true);
    PERFORM set_config('request.jwt.claims','{"role":"anon"}',true);
END;
$anon_context3$;
SET LOCAL ROLE anon;
DO $denied$
BEGIN
    BEGIN
        PERFORM public.cuantoes_escolar_parent_card(current_setting('ce.qa10.session_a'),2027);
        RAISE EXCEPTION 'FALLO: tarjeta accesible tras revocacion';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_parent_card(current_setting('ce.qa10.session_b'),2027);
        RAISE EXCEPTION 'FALLO: tarjeta accesible tras expiracion';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END;
$denied$;
RESET ROLE;
DO $audit$
DECLARE a uuid:=current_setting('ce.qa10.a')::uuid; v_actor uuid:=current_setting('ce.qa10.actor')::uuid;
BEGIN
    IF (SELECT count(*) FROM escolar.audit_log WHERE business_id=a AND entity_id=a AND actor_id=v_actor AND event='business_profile_updated')<>2
       OR EXISTS (SELECT 1 FROM escolar.audit_log WHERE business_id=a AND event='business_profile_updated'
           AND (details IS NULL OR details NOT IN (
             jsonb_build_object('name_changed',true,'whatsapp_changed',true,'payment_details_changed',true),
             jsonb_build_object('name_changed',false,'whatsapp_changed',true,'payment_details_changed',true)))) THEN
        RAISE EXCEPTION 'FALLO: auditoria faltante, duplicada o contiene datos innecesarios';
    END IF;
    IF (SELECT count(*) FROM escolar.payments WHERE business_id=a)<>1 OR (SELECT count(*) FROM escolar.students WHERE business_id=a)<>1 THEN
        RAISE EXCEPTION 'FALLO: registros historicos alterados';
    END IF;
END;
$audit$;
ROLLBACK;
SELECT 'OK: perfil, permisos, aislamiento, tarjeta, revocacion y auditoria; datos temporales revertidos' AS resultado;
