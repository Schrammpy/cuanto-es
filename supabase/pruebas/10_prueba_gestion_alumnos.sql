-- CuantoEs Escolar / QA 07A. Run entire file as postgres in SQL Editor.
-- All test records belong to new temporary businesses; final rollback removes them.
BEGIN;
DO $setup$
DECLARE v_actor uuid; v_business uuid; v_other uuid; v_operator uuid; v_sig text; v_table text;
BEGIN
    SELECT m.user_id INTO v_actor FROM escolar.members m WHERE m.role='owner' LIMIT 1;
    IF v_actor IS NULL THEN RAISE EXCEPTION 'FALLO: falta un propietario de prueba'; END IF;
    FOREACH v_sig IN ARRAY ARRAY[
        'public.cuantoes_escolar_update_student(uuid,uuid,text,text,text,text,boolean)',
        'public.cuantoes_escolar_student_installments(uuid,uuid,integer)',
        'public.cuantoes_escolar_adjust_future_installments(uuid,uuid,uuid,date,bigint,integer)',
        'public.cuantoes_escolar_deactivate_student(uuid,uuid,date,text)'
    ] LOOP
        IF has_function_privilege('anon',v_sig,'EXECUTE') OR NOT has_function_privilege('authenticated',v_sig,'EXECUTE') THEN
            RAISE EXCEPTION 'FALLO: permisos RPC: %',v_sig;
        END IF;
    END LOOP;
    FOREACH v_table IN ARRAY ARRAY['escolar.students','escolar.customers','escolar.contracts','escolar.installments','escolar.audit_log'] LOOP
        IF has_any_column_privilege('authenticated',v_table,'INSERT') OR has_any_column_privilege('authenticated',v_table,'UPDATE')
            OR has_table_privilege('authenticated',v_table,'DELETE') THEN RAISE EXCEPTION 'FALLO: escritura directa: %',v_table; END IF;
    END LOOP;
    INSERT INTO escolar.businesses(name) VALUES('QA 07 propietario') RETURNING id INTO v_business;
    INSERT INTO escolar.businesses(name) VALUES('QA 07 ajeno') RETURNING id INTO v_other;
    INSERT INTO escolar.businesses(name) VALUES('QA 07 operador') RETURNING id INTO v_operator;
    INSERT INTO escolar.members(business_id,user_id,role) VALUES(v_business,v_actor,'owner'),(v_operator,v_actor,'operator');
    PERFORM set_config('ce.qa07.actor',v_actor::text,true);
    PERFORM set_config('ce.qa07.business',v_business::text,true);
    PERFORM set_config('ce.qa07.other',v_other::text,true);
    PERFORM set_config('ce.qa07.operator',v_operator::text,true);
    PERFORM set_config('request.jwt.claim.sub',v_actor::text,true);
    PERFORM set_config('request.jwt.claims',json_build_object('sub',v_actor,'role','authenticated')::text,true);
END;
$setup$;
SET LOCAL ROLE authenticated;
DO $create$
DECLARE
    b uuid:=current_setting('ce.qa07.business')::uuid;
    op uuid:=current_setting('ce.qa07.operator')::uuid;
    base date:=date_trunc('month',now() AT TIME ZONE 'America/Asuncion')::date;
    last_month date:=(base+interval '5 months')::date;
    first_future date:=(base+interval '1 month')::date;
    s uuid; sib uuid; os uuid; c uuid; g uuid; q uuid; pay uuid;
    inv text; inv_sib text; r record; r2 record;
BEGIN
    s:=public.cuantoes_escolar_create_student(b,'Alumno QA 07','Colegio QA','Responsable QA 07','0981000081',300000,5,base,last_month,gen_random_uuid());
    sib:=public.cuantoes_escolar_create_student(b,'Hermano QA 07','Colegio QA','Responsable QA 07','0981000081',300000,5,base,last_month,gen_random_uuid());
    os:=public.cuantoes_escolar_create_student(op,'Alumno operador QA',NULL,'Responsable operador','0981000082',300000,5,base,last_month,gen_random_uuid());
    SELECT * INTO STRICT r FROM public.cuantoes_escolar_list_students(b) WHERE student_id=s;
    SELECT * INTO STRICT r2 FROM public.cuantoes_escolar_list_students(b) WHERE student_id=sib;
    IF r.customer_id IS DISTINCT FROM r2.customer_id THEN RAISE EXCEPTION 'FALLO: hermanos no comparten responsable'; END IF;
    c:=r.contract_id; g:=r.customer_id;
    SELECT installment_id INTO STRICT q FROM public.cuantoes_escolar_list_installments(b,first_future) WHERE student_id=s;
    PERFORM public.cuantoes_escolar_record_payment(b,q,100000,'transfer',gen_random_uuid());
    SELECT installment_id INTO STRICT q FROM public.cuantoes_escolar_list_installments(b,(base+interval '2 months')::date) WHERE student_id=s;
    pay:=public.cuantoes_escolar_record_payment(b,q,50000,'cash',gen_random_uuid());
    PERFORM public.cuantoes_escolar_void_payment(b,pay,'Anulacion QA 07');
    SELECT installment_id INTO STRICT q FROM public.cuantoes_escolar_list_installments(b,(base+interval '3 months')::date) WHERE student_id=s;
    SELECT invitation_token INTO STRICT inv FROM public.cuantoes_escolar_issue_parent_invite(b,s);
    SELECT invitation_token INTO STRICT inv_sib FROM public.cuantoes_escolar_issue_parent_invite(b,sib);
    SELECT * INTO STRICT r FROM public.cuantoes_escolar_list_students(op) WHERE student_id=os;
    BEGIN
        PERFORM public.cuantoes_escolar_adjust_future_installments(op,os,r.contract_id,first_future,350000,6);
        RAISE EXCEPTION 'FALLO: operador modifico cuotas';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_deactivate_student(op,os,first_future,'Prueba operador');
        RAISE EXCEPTION 'FALLO: operador dio de baja';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    PERFORM set_config('ce.qa07.student',s::text,true);
    PERFORM set_config('ce.qa07.sibling',sib::text,true);
    PERFORM set_config('ce.qa07.contract',c::text,true);
    PERFORM set_config('ce.qa07.guardian',g::text,true);
    PERFORM set_config('ce.qa07.base',base::text,true);
    PERFORM set_config('ce.qa07.review_quota',q::text,true);
    PERFORM set_config('ce.qa07.inv',inv,true);
    PERFORM set_config('ce.qa07.inv_sib',inv_sib,true);
END;
$create$;
RESET ROLE;
SELECT set_config('request.jwt.claim.sub','',true),set_config('request.jwt.claims','{"role":"anon"}',true);
SET LOCAL ROLE anon;
DO $parent$
DECLARE t text:=replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','');
    t2 text:=replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','');
BEGIN
    PERFORM public.cuantoes_escolar_redeem_parent_invite(current_setting('ce.qa07.inv'),t);
    PERFORM public.cuantoes_escolar_redeem_parent_invite(current_setting('ce.qa07.inv_sib'),t2);
    PERFORM public.cuantoes_escolar_parent_request_review(t,current_setting('ce.qa07.review_quota')::uuid,
        'missing_payment',100000,'Prueba de solicitud pendiente',gen_random_uuid());
    PERFORM set_config('ce.qa07.session',t,true);
    PERFORM set_config('ce.qa07.session_sib',t2,true);
END;
$parent$;
RESET ROLE;
SELECT set_config('request.jwt.claim.sub',current_setting('ce.qa07.actor'),true),
       set_config('request.jwt.claims',json_build_object('sub',current_setting('ce.qa07.actor'),'role','authenticated')::text,true);
SET LOCAL ROLE authenticated;
DO $staff$
DECLARE
    b uuid:=current_setting('ce.qa07.business')::uuid;
    other_b uuid:=current_setting('ce.qa07.other')::uuid;
    s uuid:=current_setting('ce.qa07.student')::uuid;
    sib uuid:=current_setting('ce.qa07.sibling')::uuid;
    c uuid:=current_setting('ce.qa07.contract')::uuid;
    g uuid:=current_setting('ce.qa07.guardian')::uuid;
    base date:=current_setting('ce.qa07.base')::date;
    m1 date:=(base+interval '1 month')::date;
    m2 date:=(base+interval '2 months')::date;
    m3 date:=(base+interval '3 months')::date;
    m4 date:=(base+interval '4 months')::date;
    m5 date:=(base+interval '5 months')::date;
    m date; r record; result jsonb; v_new_inv text;
BEGIN
    -- Cross-business calls must fail even when IDs are known.
    BEGIN
        PERFORM public.cuantoes_escolar_update_student(other_b,s,'Alumno cambiado','Colegio','Responsable QA 07','0981000081',true);
        RAISE EXCEPTION 'FALLO: edicion en negocio ajeno';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        PERFORM 1 FROM public.cuantoes_escolar_student_installments(other_b,s,extract(year FROM base)::integer);
        RAISE EXCEPTION 'FALLO: ficha ajena accesible';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_adjust_future_installments(other_b,s,c,m1,350000,7);
        RAISE EXCEPTION 'FALLO: ajuste ajeno';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_deactivate_student(other_b,s,m4,'Prueba ajena');
        RAISE EXCEPTION 'FALLO: baja ajena';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_adjust_future_installments(b,sib,c,m1,350000,7);
        RAISE EXCEPTION 'FALLO: contrato de otro alumno aceptado';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_adjust_future_installments(b,s,c,base,350000,7);
        RAISE EXCEPTION 'FALLO: mes actual modificable';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    -- Name/school correction alone must not revoke the guardian session.
    result:=public.cuantoes_escolar_update_student(b,s,'Alumno corregido QA','Colegio nuevo QA','Responsable QA 07','+595981000081',false);
    IF (result->>'guardian_changed')::boolean IS DISTINCT FROM false THEN RAISE EXCEPTION 'FALLO: correccion de nombre cambio responsable'; END IF;
    SELECT * INTO STRICT r FROM public.cuantoes_escolar_parent_access_status(b,s);
    IF r.active_sessions<>1 THEN RAISE EXCEPTION 'FALLO: acceso revocado sin cambio de responsable'; END IF;
    BEGIN
        PERFORM public.cuantoes_escolar_update_student(b,s,'Alumno corregido QA','Colegio nuevo QA','Nuevo responsable QA','0981000083',false);
        RAISE EXCEPTION 'FALLO: cambio de responsable sin confirmacion';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    result:=public.cuantoes_escolar_update_student(b,s,'Alumno corregido QA','Colegio nuevo QA','Nuevo responsable QA','0981000083',true);
    IF (result->>'guardian_changed')::boolean IS DISTINCT FROM true OR (result->>'revoked_accesses')::integer<>1
       OR (result->>'customer_id')::uuid=g THEN RAISE EXCEPTION 'FALLO: reasignacion o revocacion'; END IF;
    result:=public.cuantoes_escolar_update_student(b,s,'Alumno corregido QA','Colegio nuevo QA','Nuevo responsable QA','0981000083',false);
    IF (result->>'guardian_changed')::boolean IS DISTINCT FROM false THEN RAISE EXCEPTION 'FALLO: reintento de edicion'; END IF;
    SELECT * INTO STRICT r FROM public.cuantoes_escolar_list_students(b) WHERE student_id=sib;
    IF r.customer_id IS DISTINCT FROM g OR r.customer_whatsapp IS DISTINCT FROM '+595981000081' THEN RAISE EXCEPTION 'FALLO: se modifico el responsable del hermano'; END IF;
    SELECT * INTO STRICT r FROM public.cuantoes_escolar_parent_access_status(b,sib);
    IF r.active_sessions<>1 THEN RAISE EXCEPTION 'FALLO: acceso del hermano afectado'; END IF;
    -- Three protected future quotas: active partial, voided payment, open review.
    result:=public.cuantoes_escolar_adjust_future_installments(b,s,c,m1,350000,7);
    IF (result->>'updated')::integer<>2 OR (result->>'skipped')::integer<>3 THEN RAISE EXCEPTION 'FALLO: resultado de ajuste: %',result; END IF;
    result:=public.cuantoes_escolar_adjust_future_installments(b,s,c,m1,350000,7);
    IF (result->>'updated')::integer<>0 OR (result->>'unchanged')::integer<>2 OR (result->>'skipped')::integer<>3 THEN RAISE EXCEPTION 'FALLO: reintento de ajuste: %',result; END IF;
    FOREACH m IN ARRAY ARRAY[base,m1,m2,m3,m4,m5] LOOP
        SELECT * INTO STRICT r FROM public.cuantoes_escolar_student_installments(b,s,extract(year FROM m)::integer) x WHERE x.period=m;
        IF m<m4 THEN
            IF r.expected_amount<>300000 OR r.due_on<>m+4 THEN RAISE EXCEPTION 'FALLO: cuota protegida alterada %',m; END IF;
        ELSE
            IF r.expected_amount<>350000 OR r.due_on<>m+6 THEN RAISE EXCEPTION 'FALLO: cuota futura no ajustada %',m; END IF;
        END IF;
        IF m=m1 AND (r.applied_amount<>100000 OR r.pending_amount<>200000 OR r.payment_status<>'partial') THEN RAISE EXCEPTION 'FALLO: pago parcial alterado'; END IF;
        IF m=m2 AND (r.applied_amount<>0 OR r.payment_count<>1) THEN RAISE EXCEPTION 'FALLO: historial de anulacion alterado'; END IF;
        IF m=m3 AND r.pending_review IS DISTINCT FROM true THEN RAISE EXCEPTION 'FALLO: revision pendiente perdida'; END IF;
    END LOOP;
    BEGIN
        PERFORM public.cuantoes_escolar_deactivate_student(b,s,m1,'Baja con pagos');
        RAISE EXCEPTION 'FALLO: cancelacion de cuota pagada parcialmente';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    BEGIN
        PERFORM public.cuantoes_escolar_deactivate_student(b,s,m3,'Baja con revision');
        RAISE EXCEPTION 'FALLO: cancelacion de cuota en revision';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    SELECT * INTO STRICT r FROM public.cuantoes_escolar_list_students(b) WHERE student_id=s;
    IF NOT r.student_active OR r.installment_count<>6 THEN RAISE EXCEPTION 'FALLO: baja rechazada altero datos'; END IF;
    SELECT invitation_token INTO STRICT v_new_inv FROM public.cuantoes_escolar_issue_parent_invite(b,s);
    PERFORM set_config('ce.qa07.new_inv',v_new_inv,true);
    result:=public.cuantoes_escolar_deactivate_student(b,s,m4,'Fin de servicio QA');
    IF (result->>'cancelled')::integer<>2 OR (result->>'already_inactive')::boolean IS DISTINCT FROM false THEN RAISE EXCEPTION 'FALLO: baja incorrecta: %',result; END IF;
    result:=public.cuantoes_escolar_deactivate_student(b,s,m4,'Fin de servicio QA');
    IF (result->>'already_inactive')::boolean IS DISTINCT FROM true OR (result->>'cancelled')::integer<>0 THEN RAISE EXCEPTION 'FALLO: reintento de baja'; END IF;
    SELECT * INTO STRICT r FROM public.cuantoes_escolar_list_students(b) WHERE student_id=s;
    IF r.student_active OR r.installment_count<>4 THEN RAISE EXCEPTION 'FALLO: ficha tras baja'; END IF;
    FOREACH m IN ARRAY ARRAY[m4,m5] LOOP
        SELECT * INTO STRICT r FROM public.cuantoes_escolar_student_installments(b,s,extract(year FROM m)::integer) x WHERE x.period=m;
        IF r.payment_status<>'cancelled' OR r.pending_amount<>0 OR r.expected_amount<>350000 THEN RAISE EXCEPTION 'FALLO: cuota cancelada no conserva historial'; END IF;
        IF EXISTS(SELECT 1 FROM public.cuantoes_escolar_list_installments(b,m) x WHERE x.student_id=s) THEN RAISE EXCEPTION 'FALLO: cuota cancelada sigue cobrable'; END IF;
    END LOOP;
    SELECT * INTO STRICT r FROM public.cuantoes_escolar_dashboard(m4) WHERE business_id=b;
    IF r.active_students<>1 OR r.period_installments<>1 OR r.expected_amount<>300000 THEN RAISE EXCEPTION 'FALLO: dashboard tras baja'; END IF;
END;
$staff$;
RESET ROLE;
SELECT set_config('request.jwt.claim.sub','',true),set_config('request.jwt.claims','{"role":"anon"}',true);
SET LOCAL ROLE anon;
DO $parent_check$
DECLARE y integer:=extract(year FROM current_setting('ce.qa07.base')::date)::integer; card jsonb;
    m4 date:=(current_setting('ce.qa07.base')::date+interval '4 months')::date;
    t text:=replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-',''); q jsonb;
BEGIN
    BEGIN
        PERFORM public.cuantoes_escolar_parent_card(current_setting('ce.qa07.session'),y);
        RAISE EXCEPTION 'FALLO: sesion del responsable anterior sigue activa';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    card:=public.cuantoes_escolar_parent_card(current_setting('ce.qa07.session_sib'),y);
    IF card->>'student_name' IS DISTINCT FROM 'Hermano QA 07' THEN RAISE EXCEPTION 'FALLO: sesion del hermano afectada'; END IF;
    -- A previously issued invitation for the new guardian still permits historical access.
    PERFORM public.cuantoes_escolar_redeem_parent_invite(current_setting('ce.qa07.new_inv'),t);
    card:=public.cuantoes_escolar_parent_card(t,extract(year FROM m4)::integer);
    SELECT x.value INTO STRICT q FROM jsonb_array_elements(card->'installments') x WHERE x.value->>'period'=m4::text;
    IF q->>'payment_status' IS DISTINCT FROM 'cancelled' OR (q->>'pending_amount')::bigint<>0 THEN
        RAISE EXCEPTION 'FALLO: tarjeta del padre tras la baja';
    END IF;
END;
$parent_check$;
RESET ROLE;
DO $audit$
DECLARE b uuid:=current_setting('ce.qa07.business')::uuid; s uuid:=current_setting('ce.qa07.student')::uuid; c uuid:=current_setting('ce.qa07.contract')::uuid;
BEGIN
    IF (SELECT count(*) FROM escolar.audit_log WHERE business_id=b AND entity_id=s AND event='student_updated')<>2
       OR (SELECT count(*) FROM escolar.audit_log WHERE business_id=b AND entity_id=s AND event='student_future_installments_adjusted')<>1
       OR (SELECT count(*) FROM escolar.audit_log WHERE business_id=b AND entity_id=s AND event='student_deactivated')<>1 THEN
        RAISE EXCEPTION 'FALLO: auditoria de operaciones o reintentos';
    END IF;
    IF (SELECT count(*) FROM escolar.installments WHERE business_id=b AND contract_id=c)<>6
       OR (SELECT count(*) FROM escolar.payments WHERE business_id=b)<>2
       OR (SELECT count(*) FROM escolar.review_requests WHERE business_id=b)<>1 THEN
        RAISE EXCEPTION 'FALLO: se perdieron movimientos historicos';
    END IF;
END;
$audit$;
ROLLBACK;
SELECT 'OK: edicion, cuotas futuras, baja, accesos y aislamiento; datos temporales revertidos' AS resultado;
