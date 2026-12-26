-- Initial isolated schema; run only after inventory and preferably in staging.
-- Deliberately not exposed through the Supabase Data API yet.
begin;
create schema escolar;
revoke all on schema escolar from public, anon, authenticated;
create table escolar.businesses (
 id uuid primary key default gen_random_uuid(),
 name text not null check (length(trim(name)) between 1 and 120),
 sector text not null default 'school_transport' check (sector = 'school_transport'),
 created_at timestamptz not null default now()
);
create table escolar.members (
 business_id uuid not null references escolar.businesses(id),
 user_id uuid not null references auth.users(id),
 role text not null check (role in ('owner','operator')),
 primary key (business_id,user_id)
);
create table escolar.customers (
 id uuid primary key default gen_random_uuid(), business_id uuid not null references escolar.businesses(id),
 name text not null, whatsapp text not null, unique (business_id,id)
);
create table escolar.students (
 id uuid primary key default gen_random_uuid(), business_id uuid not null references escolar.businesses(id),
 customer_id uuid not null, name text not null, school text, active boolean not null default true,
 unique (business_id,id), foreign key (business_id,customer_id) references escolar.customers(business_id,id)
);
create table escolar.contracts (
 id uuid primary key default gen_random_uuid(), business_id uuid not null references escolar.businesses(id), student_id uuid not null,
 starts_on date not null, ends_on date not null check (ends_on >= starts_on), monthly_fee bigint not null check (monthly_fee > 0),
 due_day integer not null default 5 check (due_day between 1 and 28), unique(business_id,id),
 foreign key (business_id,student_id) references escolar.students(business_id,id)
);
create table escolar.installments (
 id uuid primary key default gen_random_uuid(), business_id uuid not null references escolar.businesses(id), contract_id uuid not null,
 period date not null check (extract(day from period)=1), due_on date not null, amount bigint not null check(amount>0),
 cancelled_at timestamptz, unique(business_id,id), unique(contract_id,period),
 foreign key(business_id,contract_id) references escolar.contracts(business_id,id)
);
create table escolar.payments (
 id uuid primary key default gen_random_uuid(), business_id uuid not null references escolar.businesses(id),
 amount bigint not null check(amount>0), method text not null check(method in ('cash','transfer','qr','other')),
 received_at timestamptz not null default now(), recorded_by uuid not null references auth.users(id),
 request_id uuid not null, voided_at timestamptz, voided_by uuid references auth.users(id), void_reason text,
 unique(business_id,id), unique(business_id,request_id)
);
create table escolar.allocations (
 business_id uuid not null, payment_id uuid not null, installment_id uuid not null, amount bigint not null check(amount>0),
 primary key(payment_id,installment_id), foreign key(business_id,payment_id) references escolar.payments(business_id,id),
 foreign key(business_id,installment_id) references escolar.installments(business_id,id)
);
create table escolar.subscriptions (
 business_id uuid not null references escolar.businesses(id), period date not null check(extract(day from period)=1),
 amount bigint not null default 40000 check(amount>=0), paid_at timestamptz, primary key(business_id,period)
);
create table escolar.audit_log (
 id bigint generated always as identity primary key, business_id uuid not null references escolar.businesses(id),
 actor_id uuid references auth.users(id), event text not null, entity_id uuid, created_at timestamptz not null default now()
);
do $$ declare t record; begin
 for t in select tablename from pg_tables where schemaname='escolar' loop
 execute format('alter table escolar.%I enable row level security',t.tablename);
 end loop;
end $$;
revoke all on all tables in schema escolar from public, anon, authenticated;
commit;
