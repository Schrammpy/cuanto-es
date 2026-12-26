-- Optional integration test in SQL Editor (postgres). Requires an existing owner.
-- Temporary fixture rows are always rolled back; no auth.users are inserted.
-- If an assertion fails, the transaction is aborted; issue ROLLBACK if necessary.
begin;
do $setup$
declare v_user uuid; v_allowed uuid; v_denied uuid; v_customer uuid; v_student uuid; v_contract uuid; v_installment uuid; v_payment uuid;
begin
  select user_id into v_user from escolar.members where role='owner' limit 1;
  if v_user is null then raise exception 'Primero ejecutar 03_alta_transportista.sql'; end if;
  insert into escolar.businesses(name) values('QA temporal A') returning id into v_allowed;
  insert into escolar.businesses(name) values('QA temporal B') returning id into v_denied;
  insert into escolar.members values(v_allowed,v_user,'owner');
  insert into escolar.customers(business_id,name,whatsapp) values(v_allowed,'QA','000000000') returning id into v_customer;
  insert into escolar.students(business_id,customer_id,name) values(v_allowed,v_customer,'QA') returning id into v_student;
  insert into escolar.contracts(business_id,student_id,starts_on,ends_on,monthly_fee) values(v_allowed,v_student,'2027-02-01','2027-11-30',300000) returning id into v_contract;
  insert into escolar.installments(business_id,contract_id,period,due_on,amount) values(v_allowed,v_contract,'2027-02-01','2027-02-05',300000) returning id into v_installment;
  insert into escolar.payments(business_id,amount,method,recorded_by,request_id) values(v_allowed,100000,'cash',v_user,gen_random_uuid()) returning id into v_payment;
  insert into escolar.allocations values(v_allowed,v_payment,v_installment,100000);
  insert into escolar.payments(business_id,amount,method,recorded_by,request_id,voided_at,voided_by,void_reason) values(v_allowed,50000,'cash',v_user,gen_random_uuid(),now(),v_user,'QA') returning id into v_payment;
  insert into escolar.allocations values(v_allowed,v_payment,v_installment,50000);
  insert into escolar.customers(business_id,name,whatsapp) values(v_denied,'QA B','000000000') returning id into v_customer;
  insert into escolar.students(business_id,customer_id,name) values(v_denied,v_customer,'QA B') returning id into v_student;
  insert into escolar.contracts(business_id,student_id,starts_on,ends_on,monthly_fee) values(v_denied,v_student,'2027-02-01','2027-11-30',400000) returning id into v_contract;
  insert into escolar.installments(business_id,contract_id,period,due_on,amount) values(v_denied,v_contract,'2027-02-01','2027-02-05',400000) returning id into v_installment;
  insert into escolar.payments(business_id,amount,method,recorded_by,request_id) values(v_denied,200000,'cash',v_user,gen_random_uuid()) returning id into v_payment;
  insert into escolar.allocations values(v_denied,v_payment,v_installment,200000);
  perform set_config('ce.qa.allowed',v_allowed::text,true);
  perform set_config('ce.qa.denied',v_denied::text,true);
  perform set_config('request.jwt.claim.sub',v_user::text,true);
  perform set_config('request.jwt.claims',json_build_object('sub',v_user,'role','authenticated')::text,true);
end;
$setup$;
set local role authenticated;
do $test$
declare d record;
begin
  select * into d from public.cuantoes_escolar_dashboard('2027-02-01') where business_id=current_setting('ce.qa.allowed')::uuid;
  if not found or d.active_students<>1 or d.period_installments<>1 or d.expected_amount<>300000 or d.applied_amount<>100000 or d.pending_amount<>200000 then
    raise exception 'FALLO: resumen de cobro parcial o anulado incorrecto';
  end if;
  if exists(select 1 from public.cuantoes_escolar_dashboard('2027-02-01') where business_id=current_setting('ce.qa.denied')::uuid) then raise exception 'FALLO: fuga entre negocios'; end if;
  if exists(select 1 from escolar.businesses where id=current_setting('ce.qa.denied')::uuid) then raise exception 'FALLO: RLS de negocios'; end if;
  if exists(select 1 from escolar.students where business_id=current_setting('ce.qa.denied')::uuid)
    or exists(select 1 from escolar.installments where business_id=current_setting('ce.qa.denied')::uuid)
    or exists(select 1 from escolar.payments where business_id=current_setting('ce.qa.denied')::uuid)
    or exists(select 1 from escolar.allocations where business_id=current_setting('ce.qa.denied')::uuid) then
    raise exception 'FALLO: fuga de datos de otro negocio';
  end if;
  perform set_config('request.jwt.claim.sub',gen_random_uuid()::text,true);
  perform set_config('request.jwt.claims','{}',true);
  if exists(select 1 from public.cuantoes_escolar_dashboard('2027-02-01')) then raise exception 'FALLO: usuario sin membresia recibe datos'; end if;
  perform set_config('request.jwt.claim.sub','',true);
  perform set_config('request.jwt.claims','{}',true);
  if exists(select 1 from public.cuantoes_escolar_dashboard('2027-02-01')) then raise exception 'FALLO: usuario sin identidad recibe datos'; end if;
  raise notice 'OK: aislamiento, pago parcial, anulacion y usuario sin identidad';
end;
$test$;
reset role;
rollback;
select 'OK: pruebas completadas; filas temporales revertidas' as resultado;
