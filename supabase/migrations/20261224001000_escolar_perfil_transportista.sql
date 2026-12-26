-- CuantoEs Escolar / Entrega 10A. Requires 01 through 07A.
-- Run this complete file as postgres. No changes to public website tables.
BEGIN;

-- Protect the existing annual card against replacement of an unknown version.
-- The reference is the effective 05A function; CRLF and outer whitespace are ignored.
DO $preflight$
DECLARE v_source text;
BEGIN
    SELECT p.prosrc INTO v_source FROM pg_catalog.pg_proc p
    WHERE p.oid=to_regprocedure('public.cuantoes_escolar_parent_card(text,integer)');
    IF v_source IS NULL OR md5(btrim(replace(v_source,chr(13),''),E' \t\n')) <> '181a209b674d9299c32b9d2d05aa494b' THEN
        RAISE EXCEPTION 'La RPC parent_card no coincide con la referencia 05A. Detener y revisar la definicion actual; no se aplicaron cambios.';
    END IF;
END;
$preflight$;

-- Separate optional contact/payment information from the existing business record.
-- No default data, no backfill, no direct grants and no new exposed schema.
CREATE TABLE escolar.business_profiles (
    business_id uuid PRIMARY KEY REFERENCES escolar.businesses(id),
    whatsapp text CHECK (whatsapp IS NULL OR whatsapp ~ '^\+5959[0-9]{8}$'),
    bank_name text CHECK (bank_name IS NULL OR char_length(bank_name) BETWEEN 1 AND 120),
    account_holder text CHECK (account_holder IS NULL OR char_length(account_holder) BETWEEN 1 AND 120),
    account_number text CHECK (account_number IS NULL OR char_length(account_number) BETWEEN 1 AND 80),
    payment_alias text CHECK (payment_alias IS NULL OR char_length(payment_alias) BETWEEN 1 AND 80),
    payment_instructions text CHECK (payment_instructions IS NULL OR char_length(payment_instructions) BETWEEN 1 AND 500),
    updated_at timestamptz NOT NULL DEFAULT now(),
    CHECK ((account_number IS NULL AND payment_alias IS NULL) OR account_holder IS NOT NULL),
    CHECK (account_number IS NULL OR bank_name IS NOT NULL)
);
ALTER TABLE escolar.business_profiles ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON escolar.business_profiles FROM PUBLIC, anon, authenticated, service_role;

-- Internal read helper: called only after the caller has established business scope.
-- Never grant execution directly to clients.
CREATE FUNCTION escolar.business_profile_json(p_business_id uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY INVOKER SET search_path = ''
AS $fn$
    SELECT jsonb_build_object(
        'business_name',b.name,'whatsapp',p.whatsapp,'bank_name',p.bank_name,
        'account_holder',p.account_holder,'account_number',p.account_number,
        'payment_alias',p.payment_alias,'payment_instructions',p.payment_instructions)
    FROM escolar.businesses b
    LEFT JOIN escolar.business_profiles p ON p.business_id=b.id
    WHERE b.id=p_business_id;
$fn$;
REVOKE ALL ON FUNCTION escolar.business_profile_json(uuid) FROM PUBLIC,anon,authenticated,service_role;

-- Owners and operators may read the profile of their own business only.
CREATE FUNCTION public.cuantoes_escolar_get_business_profile(p_business_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $fn$
BEGIN
    PERFORM escolar.require_payment_member(p_business_id,false,false);
    RETURN escolar.business_profile_json(p_business_id);
END;
$fn$;

-- Full replacement of the optional profile fields; NULL or blank clears a field.
-- Only owners can change payment destinations or the existing commercial name.
-- The shared business lock serializes changes with existing Escolar writers.
CREATE FUNCTION public.cuantoes_escolar_update_business_profile(
    p_business_id uuid,p_business_name text,p_whatsapp text,p_bank_name text,
    p_account_holder text,p_account_number text,p_payment_alias text,p_payment_instructions text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $fn$
DECLARE
    v_actor uuid;
    v_name text := regexp_replace(coalesce(p_business_name,''),'^[[:space:]]+|[[:space:]]+$','','g');
    v_phone text := nullif(regexp_replace(coalesce(p_whatsapp,''),'^[[:space:]]+|[[:space:]]+$','','g'),'');
    v_bank text := nullif(regexp_replace(coalesce(p_bank_name,''),'^[[:space:]]+|[[:space:]]+$','','g'),'');
    v_holder text := nullif(regexp_replace(coalesce(p_account_holder,''),'^[[:space:]]+|[[:space:]]+$','','g'),'');
    v_account text := nullif(regexp_replace(coalesce(p_account_number,''),'^[[:space:]]+|[[:space:]]+$','','g'),'');
    v_alias text := nullif(regexp_replace(coalesce(p_payment_alias,''),'^[[:space:]]+|[[:space:]]+$','','g'),'');
    v_instructions text := nullif(regexp_replace(coalesce(p_payment_instructions,''),'^[[:space:]]+|[[:space:]]+$','','g'),'');
    v_before jsonb;
    v_after jsonb;
BEGIN
    v_actor := escolar.require_payment_member(p_business_id,true,true);
    IF char_length(v_name) NOT BETWEEN 1 AND 120
       OR coalesce(char_length(v_bank),0)>120 OR coalesce(char_length(v_holder),0)>120
       OR coalesce(char_length(v_account),0)>80 OR coalesce(char_length(v_alias),0)>80
       OR coalesce(char_length(v_instructions),0)>500 THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Revisa el nombre comercial y la longitud de los datos de pago.';
    END IF;
    IF v_phone IS NOT NULL THEN
        v_phone := regexp_replace(v_phone,'[[:space:]()+.-]','','g');
        IF v_phone ~ '^09[0-9]{8}$' THEN v_phone := '+595'||substring(v_phone FROM 2);
        ELSIF v_phone ~ '^9[0-9]{8}$' THEN v_phone := '+595'||v_phone;
        ELSIF v_phone ~ '^5959[0-9]{8}$' THEN v_phone := '+'||v_phone;
        ELSE RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Ingresa un numero de celular paraguayo valido.';
        END IF;
    END IF;
    IF (v_account IS NOT NULL OR v_alias IS NOT NULL) AND v_holder IS NULL THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Indica el titular de la cuenta o del alias.';
    END IF;
    IF v_account IS NOT NULL AND v_bank IS NULL THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Indica el banco de la cuenta.';
    END IF;
    v_before := escolar.business_profile_json(p_business_id);
    v_after := jsonb_build_object('business_name',v_name,'whatsapp',v_phone,'bank_name',v_bank,
        'account_holder',v_holder,'account_number',v_account,'payment_alias',v_alias,'payment_instructions',v_instructions);
    IF v_before IS NOT DISTINCT FROM v_after THEN RETURN v_before; END IF;
    IF v_before->>'business_name' IS DISTINCT FROM v_name THEN
        UPDATE escolar.businesses b SET name=v_name WHERE b.id=p_business_id;
    END IF;
    IF (v_before - 'business_name') IS DISTINCT FROM (v_after - 'business_name') THEN
        INSERT INTO escolar.business_profiles(business_id,whatsapp,bank_name,account_holder,account_number,payment_alias,payment_instructions)
        VALUES(p_business_id,v_phone,v_bank,v_holder,v_account,v_alias,v_instructions)
        ON CONFLICT(business_id) DO UPDATE SET whatsapp=EXCLUDED.whatsapp,bank_name=EXCLUDED.bank_name,
            account_holder=EXCLUDED.account_holder,account_number=EXCLUDED.account_number,
            payment_alias=EXCLUDED.payment_alias,payment_instructions=EXCLUDED.payment_instructions,updated_at=now();
    END IF;
    -- Audit the change without duplicating account numbers, aliases or phones in logs.
    INSERT INTO escolar.audit_log(business_id,actor_id,event,entity_id,details)
    VALUES(p_business_id,v_actor,'business_profile_updated',p_business_id,
        jsonb_build_object('name_changed',(v_before->'business_name') IS DISTINCT FROM (v_after->'business_name'),
            'whatsapp_changed',(v_before->'whatsapp') IS DISTINCT FROM (v_after->'whatsapp'),
            'payment_details_changed',(v_before - 'business_name' - 'whatsapp') IS DISTINCT FROM (v_after - 'business_name' - 'whatsapp')));
    RETURN escolar.business_profile_json(p_business_id);
END;
$fn$;
REVOKE ALL ON FUNCTION public.cuantoes_escolar_get_business_profile(uuid) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.cuantoes_escolar_update_business_profile(uuid,text,text,text,text,text,text,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.cuantoes_escolar_get_business_profile(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cuantoes_escolar_update_business_profile(uuid,text,text,text,text,text,text,text) TO authenticated;

-- Extend the existing card additively; preserve its authentication, scope,
-- historical amounts, installments and review logic. The current API already forwards JSON.
CREATE OR REPLACE FUNCTION public.cuantoes_escolar_parent_card(p_session_token text,p_year integer)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $fn$
DECLARE v_access escolar.parent_access%ROWTYPE; v_card jsonb;
BEGIN
    v_access := escolar.require_parent_session(p_session_token,false);
    IF p_year IS NULL OR p_year NOT BETWEEN 2020 AND 2100 THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Selecciona un anio valido.';
    END IF;
    SELECT jsonb_build_object('business_name', b.name,'student_name',s.name,'year',p_year,
        'business_profile',escolar.business_profile_json(b.id) - 'business_name',
        'installments',coalesce((
            SELECT jsonb_agg(jsonb_build_object(
                'installment_id',i.id,'period',i.period,'due_on',i.due_on,'expected_amount',i.amount,
                'applied_amount',p.applied,'pending_amount',CASE WHEN i.cancelled_at IS NOT NULL THEN 0 ELSE greatest(i.amount-p.applied,0) END,
                'payment_status',CASE WHEN i.cancelled_at IS NOT NULL THEN 'cancelled'
                    WHEN p.applied >= i.amount THEN 'paid' WHEN p.applied > 0 THEN 'partial'
                    WHEN i.due_on < (now() AT TIME ZONE 'America/Asuncion')::date THEN 'overdue' ELSE 'pending' END,
                'payments',p.history,'reviews',q.history
            ) ORDER BY i.period,i.id)
            FROM escolar.contracts k
            JOIN escolar.installments i ON i.business_id = k.business_id AND i.contract_id = k.id
            CROSS JOIN LATERAL (
                SELECT coalesce(sum(al.amount) FILTER (WHERE pay.voided_at IS NULL),0)::bigint AS applied,
                       coalesce(jsonb_agg(jsonb_build_object('amount',al.amount,'method',pay.method,
                           'received_at',pay.received_at,'voided_at',pay.voided_at) ORDER BY pay.received_at DESC,pay.id),'[]'::jsonb) AS history
                FROM escolar.allocations al JOIN escolar.payments pay ON pay.business_id = al.business_id AND pay.id = al.payment_id
                WHERE al.business_id = i.business_id AND al.installment_id = i.id
            ) p
            CROSS JOIN LATERAL (
                SELECT coalesce(jsonb_agg(jsonb_build_object('review_id',r.id,'reason',r.reason,'reported_amount',r.reported_amount,
                    'note',r.note,'status',r.status,'created_at',r.created_at,'response',r.response,'resolved_at',r.resolved_at)
                    ORDER BY r.created_at DESC,r.id),'[]'::jsonb) AS history
                FROM escolar.review_requests r
                WHERE r.business_id = v_access.business_id AND r.student_id = v_access.student_id
                  AND r.customer_id = v_access.customer_id AND r.installment_id = i.id
            ) q
            WHERE k.business_id = v_access.business_id AND k.student_id = v_access.student_id
              AND i.period >= make_date(p_year,1,1) AND i.period < make_date(p_year+1,1,1)
        ),'[]'::jsonb)) INTO v_card
    FROM escolar.students s JOIN escolar.businesses b ON b.id = s.business_id
    WHERE s.business_id = v_access.business_id AND s.id = v_access.student_id AND s.customer_id = v_access.customer_id;
    IF v_card IS NULL THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Acceso no disponible. Solicita una nueva invitacion.';
    END IF;
    RETURN v_card;
END;
$fn$;
REVOKE ALL ON FUNCTION public.cuantoes_escolar_parent_card(text,integer) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.cuantoes_escolar_parent_card(text,integer) TO anon;

NOTIFY pgrst,'reload schema';
COMMIT;
