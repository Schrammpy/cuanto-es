-- CuantoEs Escolar / QA 11A. Execute the entire file as postgres.
-- All records are new fixtures, rolled back at the end. No demo data is changed.
BEGIN;
DO $setup$
DECLARE actor uuid; a uuid; b uuid; c uuid; guardian uuid; outsider uuid;
    sig text:='public.cuantoes_escolar_reset_parent_access(uuid,uuid)';
BEGIN
    SELECT m.user_id INTO actor FROM escolar.members m WHERE m.role='owner' LIMIT 1;
    IF actor IS NULL THEN RAISE EXCEPTION 'FALLO: falta un propietario de prueba'; END IF;
    IF has_function_privilege('anon',sig,'EXECUTE') OR NOT has_function_privilege('authenticated',sig,'EXECUTE') THEN
        RAISE EXCEPTION 'FALLO: permisos RPC restablecimiento';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_class WHERE oid='escolar.parent_access'::regclass AND relrowsecurity)
       OR has_any_column_privilege('anon','escolar.parent_access','SELECT,INSERT,UPDATE')
       OR has_any_column_privilege('authenticated','escolar.parent_access','SELECT,INSERT,UPDATE')
       OR has_table_privilege('anon','escolar.parent_access','DELETE')
       OR has_table_privilege('authenticated','escolar.parent_access','DELETE') THEN
        RAISE EXCEPTION 'FALLO: permisos directos de accesos privados';
    END IF;
    INSERT INTO escolar.businesses(name) VALUES('QA 11 propietario') RETURNING id INTO a;
    INSERT INTO escolar.businesses(name) VALUES('QA 11 operador') RETURNING id INTO b;
    INSERT INTO escolar.businesses(name) VALUES('QA 11 ajeno') RETURNING id INTO c;
    INSERT INTO escolar.members(business_id,user_id,role) VALUES(a,actor,'owner'),(b,actor,'operator');
    INSERT INTO escolar.customers(business_id,name,whatsapp) VALUES(c,'Responsable QA ajeno','+595981000099') RETURNING id INTO guardian;
    INSERT INTO escolar.students(business_id,customer_id,name) VALUES(c,guardian,'Alumno QA ajeno') RETURNING id INTO outsider;
    PERFORM set_config('ce.qa11.actor',actor::text,true);
    PERFORM set_config('ce.qa11.a',a::text,true);
    PERFORM set_config('ce.qa11.b',b::text,true);
    PERFORM set_config('ce.qa11.c',c::text,true);
    PERFORM set_config('ce.qa11.outsider',outsider::text,true);
    PERFORM set_config('request.jwt.claim.sub',actor::text,true);
    PERFORM set_config('request.jwt.claims',json_build_object('sub',actor,'role','authenticated')::text,true);
END;
$setup$;
SET LOCAL ROLE authenticated;
DO $staff1$
DECLARE a uuid:=current_setting('ce.qa11.a')::uuid; b uuid:=current_setting('ce.qa11.b')::uuid;
    s uuid; sib uuid; inactive uuid; op uuid; q uuid; inv text; r record;
BEGIN
    s:=public.cuantoes_escolar_create_student(a,'Alumno QA 11','Colegio QA','Responsable QA 11','0981000081',300000,5,'2027-02-01','2027-03-01',gen_random_uuid());
    sib:=public.cuantoes_escolar_create_student(a,'Hermano QA 11','Colegio QA','Responsable QA 11','0981000081',300000,5,'2027-02-01','2027-03-01',gen_random_uuid());
    inactive:=public.cuantoes_escolar_create_student(a,'Alumno QA baja','Colegio QA','Responsable QA baja','0981000082',300000,5,'2027-02-01','2027-03-01',gen_random_uuid());
    op:=public.cuantoes_escolar_create_student(b,'Alumno QA operador','Colegio QA','Responsable QA operador','0981000083',300000,5,'2027-02-01','2027-03-01',gen_random_uuid());
    PERFORM public.cuantoes_escolar_update_business_profile(a,'QA 11 propietario','0981000084','Banco QA','Titular QA','000123','ALIAS-QA','Solo QA');
    SELECT installment_id INTO STRICT q FROM public.cuantoes_escolar_list_installments(a,'2027-02-01') WHERE student_id=s;
    PERFORM public.cuantoes_escolar_record_payment(a,q,100000,'transfer',gen_random_uuid());
    PERFORM public.cuantoes_escolar_void_payment(a,public.cuantoes_escolar_record_payment(a,q,50000,'cash',gen_random_uuid()),'Anulacion QA 11');
    PERFORM set_config('ce.qa11.s',s::text,true);
    PERFORM set_config('ce.qa11.sib',sib::text,true);
    PERFORM set_config('ce.qa11.inactive',inactive::text,true);
    PERFORM set_config('ce.qa11.op',op::text,true);
    PERFORM set_config('ce.qa11.q',q::text,true);
    SELECT invitation_token INTO STRICT inv FROM public.cuantoes_escolar_issue_parent_invite(a,s);
    PERFORM set_config('ce.qa11.inv1',inv,true);
    SELECT invitation_token INTO STRICT inv FROM public.cuantoes_escolar_issue_parent_invite(a,sib);
    PERFORM set_config('ce.qa11.inv_sib',inv,true);
    SELECT invitation_token INTO STRICT inv FROM public.cuantoes_escolar_issue_parent_invite(a,inactive);
    PERFORM set_config('ce.qa11.inv_inactive',inv,true);
    SELECT invitation_token INTO STRICT inv FROM public.cuantoes_escolar_issue_parent_invite(b,op);
    PERFORM set_config('ce.qa11.inv_op',inv,true);
    -- A reset with no access yet must also work, without disturbing another student.
    SELECT * INTO STRICT r FROM public.cuantoes_escolar_reset_parent_access(a,
        public.cuantoes_escolar_create_student(a,'Alumno QA nuevo',NULL,'Responsable QA nuevo','0981000085',300000,5,'2027-02-01','2027-03-01',gen_random_uuid()));
    IF r.revoked_count<>0 OR r.invitation_token IS NULL THEN RAISE EXCEPTION 'FALLO: restablecimiento sin acceso previo'; END IF;
END;
$staff1$;
RESET ROLE;
DO $claims1$
BEGIN
    PERFORM set_config('request.jwt.claim.sub','',true);
    PERFORM set_config('request.jwt.claims','{"role":"anon"}',true);
END;
$claims1$;
SET LOCAL ROLE anon;
DO $parents1$
DECLARE k text; session_token text; card jsonb;
BEGIN
    FOREACH k IN ARRAY ARRAY['1','_sib','_inactive','_op'] LOOP
        session_token:=replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','');
        PERFORM public.cuantoes_escolar_redeem_parent_invite(current_setting('ce.qa11.inv'||k),session_token);
        PERFORM set_config('ce.qa11.sess'||k,session_token,true);
    END LOOP;
    PERFORM public.cuantoes_escolar_parent_request_review(current_setting('ce.qa11.sess1'),current_setting('ce.qa11.q')::uuid,'missing_payment',200000,'Revision QA',gen_random_uuid());
    card:=public.cuantoes_escolar_parent_card(current_setting('ce.qa11.sess1'),2027);
    IF card->>'student_name' IS DISTINCT FROM 'Alumno QA 11'
       OR card->'business_profile'->>'account_number' IS DISTINCT FROM '000123'
       OR (card->'installments'->0->>'applied_amount')::bigint IS DISTINCT FROM 100000::bigint
       OR (card->'installments'->0->>'pending_amount')::bigint IS DISTINCT FROM 200000::bigint
       OR jsonb_array_length(card->'installments'->0->'payments') IS DISTINCT FROM 2
       OR jsonb_array_length(card->'installments'->0->'reviews') IS DISTINCT FROM 1 THEN
        RAISE EXCEPTION 'FALLO: tarjeta inicial';
    END IF;
    PERFORM set_config('ce.qa11.card',card::text,true);
    BEGIN
        PERFORM public.cuantoes_escolar_reset_parent_access(current_setting('ce.qa11.a')::uuid,current_setting('ce.qa11.s')::uuid);
        RAISE EXCEPTION 'FALLO: anon pudo restablecer acceso';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END;
$parents1$;
RESET ROLE;
-- Simulate an inactive student with a previously valid historical access (07A).
-- Only the new temporary fixture is modified; no financial records are changed.
UPDATE escolar.students SET active=false
WHERE business_id=current_setting('ce.qa11.a')::uuid AND id=current_setting('ce.qa11.inactive')::uuid;
DO $claims2$
BEGIN
    PERFORM set_config('request.jwt.claim.sub',current_setting('ce.qa11.actor'),true);
    PERFORM set_config('request.jwt.claims',json_build_object('sub',current_setting('ce.qa11.actor'),'role','authenticated')::text,true);
END;
$claims2$;
SET LOCAL ROLE authenticated;
DO $staff2$
DECLARE inv text;
BEGIN
    SELECT invitation_token INTO STRICT inv FROM public.cuantoes_escolar_issue_parent_invite(current_setting('ce.qa11.a')::uuid,current_setting('ce.qa11.s')::uuid);
    PERFORM set_config('ce.qa11.inv2',inv,true);
END;
$staff2$;
RESET ROLE;
DO $claims3$
BEGIN
    PERFORM set_config('request.jwt.claim.sub','',true);
    PERFORM set_config('request.jwt.claims','{"role":"anon"}',true);
END;
$claims3$;
SET LOCAL ROLE anon;
DO $parents2$
DECLARE t text:=replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','');
BEGIN
    PERFORM public.cuantoes_escolar_redeem_parent_invite(current_setting('ce.qa11.inv2'),t);
    PERFORM set_config('ce.qa11.sess2',t,true);
    IF public.cuantoes_escolar_parent_card(current_setting('ce.qa11.sess1'),2027) IS DISTINCT FROM current_setting('ce.qa11.card')::jsonb THEN
        RAISE EXCEPTION 'FALLO: invitacion normal desconecto la primera sesion';
    END IF;
END;
$parents2$;
RESET ROLE;
DO $claims4$
BEGIN
    PERFORM set_config('request.jwt.claim.sub',current_setting('ce.qa11.actor'),true);
    PERFORM set_config('request.jwt.claims',json_build_object('sub',current_setting('ce.qa11.actor'),'role','authenticated')::text,true);
END;
$claims4$;
SET LOCAL ROLE authenticated;
DO $staff3$
DECLARE a uuid:=current_setting('ce.qa11.a')::uuid; b uuid:=current_setting('ce.qa11.b')::uuid;
    s uuid:=current_setting('ce.qa11.s')::uuid; inactive uuid:=current_setting('ce.qa11.inactive')::uuid;
    op uuid:=current_setting('ce.qa11.op')::uuid; r record; st record; inv text;
BEGIN
    SELECT invitation_token INTO STRICT inv FROM public.cuantoes_escolar_issue_parent_invite(a,s);
    PERFORM set_config('ce.qa11.pending',inv,true);
    SELECT * INTO STRICT st FROM public.cuantoes_escolar_parent_access_status(a,s);
    IF st.active_sessions<>2 OR st.pending_invitation IS DISTINCT FROM true THEN RAISE EXCEPTION 'FALLO: estado antes del restablecimiento'; END IF;
    BEGIN
        PERFORM public.cuantoes_escolar_reset_parent_access(current_setting('ce.qa11.c')::uuid,current_setting('ce.qa11.outsider')::uuid);
        RAISE EXCEPTION 'FALLO: acceso a otro transporte';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_reset_parent_access(a,op);
        RAISE EXCEPTION 'FALLO: alumno de otro transporte';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    BEGIN
        -- Revoke succeeds first, issuance fails because the student is inactive.
        -- The exception must undo revocation and audit in the same transaction.
        PERFORM public.cuantoes_escolar_reset_parent_access(a,inactive);
        RAISE EXCEPTION 'FALLO: restablecimiento de alumno inactivo';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    SELECT * INTO STRICT st FROM public.cuantoes_escolar_parent_access_status(a,inactive);
    IF st.active_sessions<>1 OR st.pending_invitation IS DISTINCT FROM false THEN RAISE EXCEPTION 'FALLO: revocacion no revertida'; END IF;
    SELECT * INTO STRICT r FROM public.cuantoes_escolar_reset_parent_access(a,s);
    IF r.revoked_count IS DISTINCT FROM 3 OR r.invitation_token IS NULL OR r.invitation_token !~ '^[0-9a-f]{64}$'
       OR r.invitation_token IN (current_setting('ce.qa11.inv1'),current_setting('ce.qa11.inv2'),inv)
       OR r.expires_at IS DISTINCT FROM now()+interval '7 days' THEN RAISE EXCEPTION 'FALLO: nueva invitacion o cantidad revocada'; END IF;
    PERFORM set_config('ce.qa11.new',r.invitation_token,true);
    SELECT * INTO STRICT st FROM public.cuantoes_escolar_parent_access_status(a,s);
    IF st.active_sessions<>0 OR st.pending_invitation IS DISTINCT FROM true THEN RAISE EXCEPTION 'FALLO: estado despues de restablecer'; END IF;
    SELECT * INTO STRICT r FROM public.cuantoes_escolar_parent_access_status(a,current_setting('ce.qa11.sib')::uuid);
    IF r.active_sessions<>1 THEN RAISE EXCEPTION 'FALLO: hermano afectado'; END IF;
    SELECT * INTO STRICT r FROM public.cuantoes_escolar_parent_access_status(b,op);
    IF r.active_sessions<>1 THEN RAISE EXCEPTION 'FALLO: otro transporte afectado'; END IF;
    -- Operators may reset access just as they may issue and revoke invitations.
    SELECT * INTO STRICT r FROM public.cuantoes_escolar_reset_parent_access(b,op);
    IF r.revoked_count IS DISTINCT FROM 1 THEN RAISE EXCEPTION 'FALLO: restablecimiento por operador'; END IF;
    PERFORM set_config('ce.qa11.new_op',r.invitation_token,true);
END;
$staff3$;
RESET ROLE;
DO $claims5$
BEGIN
    PERFORM set_config('request.jwt.claim.sub','',true);
    PERFORM set_config('request.jwt.claims','{"role":"anon"}',true);
END;
$claims5$;
SET LOCAL ROLE anon;
DO $parents3$
DECLARE k text; t text:=replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','');
    op_token text:=replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','');
    extra text:=replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','');
BEGIN
    FOREACH k IN ARRAY ARRAY['sess1','sess2','sess_op'] LOOP
        BEGIN
            PERFORM public.cuantoes_escolar_parent_card(current_setting('ce.qa11.'||k),2027);
            RAISE EXCEPTION 'FALLO: una sesion anterior sigue activa';
        EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    END LOOP;
    BEGIN
        PERFORM public.cuantoes_escolar_parent_request_review(current_setting('ce.qa11.sess1'),current_setting('ce.qa11.q')::uuid,'other',NULL,'No debe aceptar',gen_random_uuid());
        RAISE EXCEPTION 'FALLO: sesion revocada pudo solicitar revision';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    FOREACH k IN ARRAY ARRAY['inv1','inv2','pending','inv_op'] LOOP
        BEGIN
            PERFORM public.cuantoes_escolar_redeem_parent_invite(current_setting('ce.qa11.'||k),extra);
            RAISE EXCEPTION 'FALLO: invitacion anterior aceptada';
        EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    END LOOP;
    IF public.cuantoes_escolar_parent_card(current_setting('ce.qa11.sess_sib'),2027)->>'student_name' IS DISTINCT FROM 'Hermano QA 11' THEN
        RAISE EXCEPTION 'FALLO: tarjeta de hermano afectada';
    END IF;
    IF public.cuantoes_escolar_parent_card(current_setting('ce.qa11.sess_inactive'),2027)->>'student_name' IS DISTINCT FROM 'Alumno QA baja' THEN
        RAISE EXCEPTION 'FALLO: acceso historico afectado por operacion fallida';
    END IF;
    IF public.cuantoes_escolar_redeem_parent_invite(current_setting('ce.qa11.new'),t) IS DISTINCT FROM now()+interval '365 days' THEN
        RAISE EXCEPTION 'FALLO: duracion de nueva sesion';
    END IF;
    IF public.cuantoes_escolar_parent_card(t,2027) IS DISTINCT FROM current_setting('ce.qa11.card')::jsonb THEN
        RAISE EXCEPTION 'FALLO: datos, pagos, revisiones o perfil cambiaron';
    END IF;
    BEGIN
        PERFORM public.cuantoes_escolar_redeem_parent_invite(current_setting('ce.qa11.new'),extra);
        RAISE EXCEPTION 'FALLO: nueva invitacion aceptada dos veces';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    PERFORM public.cuantoes_escolar_redeem_parent_invite(current_setting('ce.qa11.new_op'),op_token);
    IF public.cuantoes_escolar_parent_card(op_token,2027)->>'student_name' IS DISTINCT FROM 'Alumno QA operador' THEN
        RAISE EXCEPTION 'FALLO: tarjeta recuperada por operador';
    END IF;
END;
$parents3$;
RESET ROLE;
DO $audit$
DECLARE a uuid:=current_setting('ce.qa11.a')::uuid; b uuid:=current_setting('ce.qa11.b')::uuid;
    s uuid:=current_setting('ce.qa11.s')::uuid; inactive uuid:=current_setting('ce.qa11.inactive')::uuid;
    actor uuid:=current_setting('ce.qa11.actor')::uuid;
BEGIN
    IF (SELECT count(*) FROM escolar.audit_log WHERE business_id=a AND entity_id=s AND actor_id=actor AND event='parent_access_reset' AND details=jsonb_build_object('revoked_count',3))<>1
       OR (SELECT count(*) FROM escolar.audit_log WHERE business_id=b AND entity_id=current_setting('ce.qa11.op')::uuid AND actor_id=actor AND event='parent_access_reset' AND details=jsonb_build_object('revoked_count',1))<>1
       OR EXISTS(SELECT 1 FROM escolar.audit_log WHERE business_id=a AND entity_id=inactive AND event IN ('parent_access_reset','parent_access_revoked')) THEN
        RAISE EXCEPTION 'FALLO: auditoria de restablecimiento';
    END IF;
    IF (SELECT count(*) FROM escolar.parent_access WHERE business_id=a AND student_id=s AND revoked_at IS NULL AND redeemed_at IS NOT NULL AND session_expires_at>now())<>1 THEN
        RAISE EXCEPTION 'FALLO: estado final de sesion';
    END IF;
END;
$audit$;
ROLLBACK;
SELECT 'OK: restablecimiento atomico, permisos, aislamiento, accesos y datos conservados; datos temporales revertidos' AS resultado;
