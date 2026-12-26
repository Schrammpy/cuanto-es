-- QA 06A: run the whole file in Supabase SQL Editor, as postgres.
-- All fixtures and temporary admin privileges are rolled back.
BEGIN;
DO $setup$
DECLARE v_actor uuid; v_sig text; v_table text;
BEGIN
    SELECT m.user_id INTO v_actor FROM escolar.members m JOIN auth.users u ON u.id=m.user_id
        WHERE m.role='owner' AND u.email IS NOT NULL AND u.email_confirmed_at IS NOT NULL LIMIT 1;
    IF v_actor IS NULL THEN RAISE EXCEPTION 'FALLO: falta un propietario con correo confirmado'; END IF;
    FOREACH v_table IN ARRAY ARRAY['escolar.admin_users','escolar.subscription_events','escolar.subscriptions'] LOOP
        IF NOT EXISTS (SELECT 1 FROM pg_class WHERE oid=v_table::regclass AND relrowsecurity) THEN
            RAISE EXCEPTION 'FALLO: RLS inactivo: %',v_table;
        END IF;
        IF has_any_column_privilege('anon',v_table,'SELECT,INSERT,UPDATE,REFERENCES') OR has_table_privilege('anon',v_table,'DELETE,TRUNCATE,TRIGGER')
            OR has_any_column_privilege('authenticated',v_table,'SELECT,INSERT,UPDATE,REFERENCES') OR has_table_privilege('authenticated',v_table,'DELETE,TRUNCATE,TRIGGER') THEN
            RAISE EXCEPTION 'FALLO: permisos directos en %',v_table;
        END IF;
    END LOOP;
    FOREACH v_sig IN ARRAY ARRAY[
        'public.cuantoes_escolar_admin_access()',
        'public.cuantoes_escolar_admin_list(date)',
        'public.cuantoes_escolar_admin_create_business(uuid,text,uuid)',
        'public.cuantoes_escolar_admin_schedule(uuid,date,date)',
        'public.cuantoes_escolar_admin_set_paid(uuid,date,boolean,text)',
        'public.cuantoes_escolar_admin_subscription_history(uuid,date)'
    ] LOOP
        IF has_function_privilege('anon',v_sig,'EXECUTE') OR NOT has_function_privilege('authenticated',v_sig,'EXECUTE') THEN
            RAISE EXCEPTION 'FALLO: permisos RPC %',v_sig;
        END IF;
    END LOOP;
    IF has_function_privilege('anon','escolar.require_platform_admin()','EXECUTE') OR has_function_privilege('authenticated','escolar.require_platform_admin()','EXECUTE') THEN
        RAISE EXCEPTION 'FALLO: funcion interna expuesta';
    END IF;
    -- Temporarily ensure this real owner has no platform admin rights for negative tests.
    -- ROLLBACK restores the original state, even if the owner was previously an admin.
    DELETE FROM escolar.admin_users WHERE user_id=v_actor;
    PERFORM set_config('ce.qa06.actor',v_actor::text,true);
    PERFORM set_config('ce.qa06.business',gen_random_uuid()::text,true);
    PERFORM set_config('request.jwt.claim.sub',v_actor::text,true);
    PERFORM set_config('request.jwt.claims',json_build_object('sub',v_actor,'role','authenticated')::text,true);
END;
$setup$;
SET LOCAL ROLE authenticated;
DO $denied$
DECLARE v_actor uuid:=current_setting('ce.qa06.actor')::uuid; v_business uuid:=current_setting('ce.qa06.business')::uuid;
BEGIN
    IF public.cuantoes_escolar_admin_access() IS DISTINCT FROM false THEN RAISE EXCEPTION 'FALLO: propietario reconocido como admin'; END IF;
    BEGIN PERFORM public.cuantoes_escolar_admin_list('2027-02-01'); RAISE EXCEPTION 'FALLO: lista admin abierta'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN PERFORM public.cuantoes_escolar_admin_create_business(v_actor,'QA negado',v_business); RAISE EXCEPTION 'FALLO: alta admin abierta'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN PERFORM public.cuantoes_escolar_admin_schedule(v_business,'2027-02-01','2027-11-01'); RAISE EXCEPTION 'FALLO: generacion admin abierta'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN PERFORM public.cuantoes_escolar_admin_set_paid(v_business,'2027-02-01',true,NULL); RAISE EXCEPTION 'FALLO: cobro admin abierto'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN PERFORM public.cuantoes_escolar_admin_subscription_history(v_business,'2027-02-01'); RAISE EXCEPTION 'FALLO: historial admin abierto'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END;
$denied$;
RESET ROLE;
INSERT INTO escolar.admin_users(user_id) VALUES(current_setting('ce.qa06.actor')::uuid);
SET LOCAL ROLE authenticated;
DO $admin$
DECLARE
    v_actor uuid:=current_setting('ce.qa06.actor')::uuid;
    v_business uuid:=current_setting('ce.qa06.business')::uuid;
    v_row record;
BEGIN
    IF public.cuantoes_escolar_admin_access() IS DISTINCT FROM true THEN RAISE EXCEPTION 'FALLO: admin no reconocido'; END IF;
    IF public.cuantoes_escolar_admin_create_business(v_actor,'QA Administracion 06',v_business) IS DISTINCT FROM v_business THEN RAISE EXCEPTION 'FALLO: alta admin'; END IF;
    IF public.cuantoes_escolar_admin_create_business(v_actor,'QA Administracion 06',v_business) IS DISTINCT FROM v_business THEN RAISE EXCEPTION 'FALLO: reintento alta'; END IF;
    BEGIN
        PERFORM public.cuantoes_escolar_admin_create_business(v_actor,'QA nombre distinto',v_business);
        RAISE EXCEPTION 'FALLO: alta reutilizada con otro nombre';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    SELECT * INTO STRICT v_row FROM public.cuantoes_escolar_admin_list('2027-02-01') l WHERE l.business_id=v_business;
    IF v_row.subscription_status IS DISTINCT FROM 'not_scheduled' OR v_row.subscription_amount IS NOT NULL OR v_row.active_students IS DISTINCT FROM 0::bigint THEN RAISE EXCEPTION 'FALLO: estado inicial'; END IF;
    BEGIN
        PERFORM public.cuantoes_escolar_admin_schedule(v_business,'2027-02-01','2028-01-01'); RAISE EXCEPTION 'FALLO: periodo fuera de 2027 aceptado';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    IF public.cuantoes_escolar_admin_schedule(v_business,'2027-02-01','2027-11-01') IS DISTINCT FROM 10 THEN RAISE EXCEPTION 'FALLO: generacion 10 cuotas'; END IF;
    IF public.cuantoes_escolar_admin_schedule(v_business,'2027-02-01','2027-11-01') IS DISTINCT FROM 0 THEN RAISE EXCEPTION 'FALLO: generacion duplicada'; END IF;
    SELECT * INTO STRICT v_row FROM public.cuantoes_escolar_admin_list('2027-02-01') l WHERE l.business_id=v_business;
    IF v_row.subscription_status IS DISTINCT FROM 'pending' OR v_row.subscription_amount IS DISTINCT FROM 40000::bigint THEN RAISE EXCEPTION 'FALLO: precio o estado inicial'; END IF;
    IF public.cuantoes_escolar_admin_set_paid(v_business,'2027-02-01',true,'Transferencia QA') IS DISTINCT FROM true THEN RAISE EXCEPTION 'FALLO: confirmar pago'; END IF;
    IF public.cuantoes_escolar_admin_set_paid(v_business,'2027-02-01',true,'Transferencia QA') IS DISTINCT FROM false THEN RAISE EXCEPTION 'FALLO: confirmacion duplicada'; END IF;
    SELECT * INTO STRICT v_row FROM public.cuantoes_escolar_admin_list('2027-02-01') l WHERE l.business_id=v_business;
    IF v_row.subscription_status IS DISTINCT FROM 'paid' OR v_row.subscription_paid_at IS NULL THEN RAISE EXCEPTION 'FALLO: estado pagado'; END IF;
    BEGIN
        PERFORM public.cuantoes_escolar_admin_set_paid(v_business,'2027-02-01',false,NULL); RAISE EXCEPTION 'FALLO: reversion sin motivo';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    IF public.cuantoes_escolar_admin_set_paid(v_business,'2027-02-01',false,'Error de registro QA') IS DISTINCT FROM true THEN RAISE EXCEPTION 'FALLO: revertir confirmacion'; END IF;
    SELECT * INTO STRICT v_row FROM public.cuantoes_escolar_admin_list('2027-02-01') l WHERE l.business_id=v_business;
    IF v_row.subscription_status IS DISTINCT FROM 'pending' OR v_row.subscription_paid_at IS NOT NULL THEN RAISE EXCEPTION 'FALLO: estado tras reversion'; END IF;
    IF (SELECT count(*) FROM public.cuantoes_escolar_admin_subscription_history(v_business,'2027-02-01')) <> 3 THEN RAISE EXCEPTION 'FALLO: auditoria de suscripcion'; END IF;
    IF NOT EXISTS (SELECT 1 FROM public.cuantoes_escolar_admin_subscription_history(v_business,'2027-02-01') h WHERE h.action='reopened' AND h.note='Error de registro QA' AND h.old_paid_at IS NOT NULL AND h.new_paid_at IS NULL) THEN RAISE EXCEPTION 'FALLO: motivo o auditoria de reversion'; END IF;
END;
$admin$;
RESET ROLE;
DO $verify$
DECLARE v_business uuid:=current_setting('ce.qa06.business')::uuid;
BEGIN
    IF (SELECT count(*) FROM escolar.subscriptions s WHERE s.business_id=v_business) <> 10
        OR (SELECT sum(s.amount) FROM escolar.subscriptions s WHERE s.business_id=v_business) IS DISTINCT FROM 400000::numeric THEN
        RAISE EXCEPTION 'FALLO: total comercial anual';
    END IF;
    IF EXISTS (SELECT 1 FROM escolar.payments p WHERE p.business_id=v_business) OR EXISTS (SELECT 1 FROM escolar.installments i WHERE i.business_id=v_business) THEN
        RAISE EXCEPTION 'FALLO: suscripciones mezcladas con cobros de alumnos';
    END IF;
    IF (SELECT count(*) FROM escolar.audit_log a WHERE a.business_id=v_business AND a.event='platform_business_created') <> 1 THEN
        RAISE EXCEPTION 'FALLO: auditoria de alta';
    END IF;
END;
$verify$;
ROLLBACK;
SELECT 'OK: administracion, suscripciones, auditoria y permisos; datos temporales revertidos' AS resultado;
