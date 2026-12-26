-- Entrega 02. Version reejecutable despues de 01_escolar_schema.sql.
-- No exponer escolar en Data API. Solo se agrega una RPC de lectura en public.
-- Todas las operaciones se ejecutan con los permisos del usuario (SECURITY INVOKER).
begin;

grant usage on schema escolar to authenticated;
-- Minimal read permissions. No direct write permissions are granted.
grant select on escolar.members, escolar.businesses to authenticated;
grant select (business_id, active) on escolar.students to authenticated;
grant select (id, business_id, period, amount, cancelled_at) on escolar.installments to authenticated;
grant select (business_id, installment_id, payment_id, amount) on escolar.allocations to authenticated;
grant select (business_id, id, voided_at) on escolar.payments to authenticated;

drop policy if exists escolar_members_self_read on escolar.members;
create policy escolar_members_self_read on escolar.members
  for select to authenticated using (user_id = (select auth.uid()));
drop policy if exists escolar_business_member_read on escolar.businesses;
create policy escolar_business_member_read on escolar.businesses
  for select to authenticated using (id in (select m.business_id from escolar.members m where m.user_id = (select auth.uid())));
drop policy if exists escolar_students_member_read on escolar.students;
create policy escolar_students_member_read on escolar.students
  for select to authenticated using (business_id in (select m.business_id from escolar.members m where m.user_id = (select auth.uid())));
drop policy if exists escolar_installments_member_read on escolar.installments;
create policy escolar_installments_member_read on escolar.installments
  for select to authenticated using (business_id in (select m.business_id from escolar.members m where m.user_id = (select auth.uid())));
drop policy if exists escolar_allocations_member_read on escolar.allocations;
create policy escolar_allocations_member_read on escolar.allocations
  for select to authenticated using (business_id in (select m.business_id from escolar.members m where m.user_id = (select auth.uid())));
drop policy if exists escolar_payments_member_read on escolar.payments;
create policy escolar_payments_member_read on escolar.payments
  for select to authenticated using (business_id in (select m.business_id from escolar.members m where m.user_id = (select auth.uid())));

create index if not exists escolar_members_user_idx on escolar.members(user_id, business_id);
create index if not exists escolar_students_business_active_idx on escolar.students(business_id, active);
create index if not exists escolar_installments_business_period_idx on escolar.installments(business_id, period) where cancelled_at is null;
create index if not exists escolar_allocations_installment_idx on escolar.allocations(business_id, installment_id);

create or replace function public.cuantoes_escolar_dashboard(p_period date)
returns table (
  business_id uuid, business_name text, member_role text,
  active_students bigint, period_installments bigint,
  expected_amount bigint, applied_amount bigint, pending_amount bigint
)
language sql stable security invoker set search_path = ''
as $fn$
  select b.id, b.name, m.role,
    (select count(*) from escolar.students s where s.business_id = b.id and s.active),
    d.n, d.expected, d.applied, d.pending
  from escolar.members m
  join escolar.businesses b on b.id = m.business_id
  cross join lateral (
    select count(*) as n,
      coalesce(sum(i.amount), 0)::bigint as expected,
      coalesce(sum(coalesce(a.applied, 0)), 0)::bigint as applied,
      coalesce(sum(greatest(i.amount - coalesce(a.applied, 0), 0)), 0)::bigint as pending
    from escolar.installments i
    left join lateral (
      select sum(al.amount) as applied
      from escolar.allocations al
      join escolar.payments p on p.id = al.payment_id and p.business_id = al.business_id
      where al.installment_id = i.id and al.business_id = i.business_id and p.voided_at is null
    ) a on true
    where i.business_id = b.id and i.period = p_period and i.cancelled_at is null
  ) d
  where m.user_id = (select auth.uid())
    and p_period is not null and extract(day from p_period) = 1
  order by b.name, b.id;
$fn$;
revoke all on function public.cuantoes_escolar_dashboard(date) from public, anon, authenticated, service_role;
grant execute on function public.cuantoes_escolar_dashboard(date) to authenticated;

notify pgrst, 'reload schema';
commit;
