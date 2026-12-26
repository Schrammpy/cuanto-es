-- CuantoEs Escolar / Entrega 06A: commercial administration for 2027.
-- Requires 01-05A. Existing payment, parent and public website functions are unchanged.
-- No schema exposure, no automatic customer suspension, no service-role key required.
BEGIN;

CREATE TABLE IF NOT EXISTS escolar.admin_users (
    user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS escolar.subscription_events (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    business_id uuid NOT NULL,
    period date NOT NULL,
    actor_id uuid NOT NULL REFERENCES auth.users(id),
    action text NOT NULL CHECK (action IN ('scheduled','paid','reopened')),
    old_paid_at timestamptz,
    new_paid_at timestamptz,
    note text CHECK (note IS NULL OR char_length(note) <= 500),
    created_at timestamptz NOT NULL DEFAULT now(),
    FOREIGN KEY (business_id,period) REFERENCES escolar.subscriptions(business_id,period)
);
ALTER TABLE escolar.admin_users ENABLE ROW LEVEL SECURITY;
ALTER TABLE escolar.subscription_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE escolar.admin_users, escolar.subscription_events, escolar.subscriptions
    FROM PUBLIC, anon, authenticated, service_role;
CREATE INDEX IF NOT EXISTS escolar_subscription_events_business_period_idx
    ON escolar.subscription_events(business_id,period,id);

-- Only users explicitly provisioned by the platform owner can use admin RPCs.
CREATE OR REPLACE FUNCTION escolar.require_platform_admin()
RETURNS uuid LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path = ''
AS $fn$
DECLARE v_actor uuid := auth.uid();
BEGIN
    IF v_actor IS NULL OR NOT EXISTS (
        SELECT 1 FROM escolar.admin_users a WHERE a.user_id = v_actor
    ) THEN
        RAISE EXCEPTION USING ERRCODE='42501', MESSAGE='Acceso reservado a administradores de CuantoEs.';
    END IF;
    RETURN v_actor;
END;
$fn$;
REVOKE ALL ON FUNCTION escolar.require_platform_admin() FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.cuantoes_escolar_admin_access()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $fn$
    SELECT EXISTS (SELECT 1 FROM escolar.admin_users a WHERE a.user_id = auth.uid());
$fn$;

-- List commercial data only: no names of minors or their families, no payment details.
CREATE OR REPLACE FUNCTION public.cuantoes_escolar_admin_list(p_period date)
RETURNS TABLE (
    business_id uuid, business_name text, owner_emails text[], active_students bigint,
    period date, subscription_amount bigint, subscription_paid_at timestamptz,
    subscription_status text
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $fn$
BEGIN
    PERFORM escolar.require_platform_admin();
    IF p_period IS NULL OR NOT isfinite(p_period) OR extract(day FROM p_period) <> 1
        OR p_period NOT BETWEEN DATE '2027-01-01' AND DATE '2027-12-01' THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Selecciona un mes de 2027.';
    END IF;
    RETURN QUERY
    SELECT b.id, b.name,
        ARRAY(SELECT u.email::text FROM escolar.members m JOIN auth.users u ON u.id=m.user_id
              WHERE m.business_id=b.id AND m.role='owner' AND u.email IS NOT NULL ORDER BY u.email),
        (SELECT count(*) FROM escolar.students s WHERE s.business_id=b.id AND s.active),
        p_period, su.amount, su.paid_at,
        CASE WHEN su.business_id IS NULL THEN 'not_scheduled'
             WHEN su.paid_at IS NULL THEN 'pending' ELSE 'paid' END
    FROM escolar.businesses b
    LEFT JOIN escolar.subscriptions su ON su.business_id=b.id AND su.period=p_period
    WHERE b.sector='school_transport'
    ORDER BY lower(b.name),b.id;
END;
$fn$;

-- Onboard an already confirmed Auth user. The caller supplies a random UUID,
-- which becomes the business ID and makes identical retries safe.
-- Creating a Supabase Auth user remains a manual step in the dashboard.
CREATE OR REPLACE FUNCTION public.cuantoes_escolar_admin_create_business(
    p_owner_id uuid, p_name text, p_request_id uuid
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $fn$
DECLARE
    v_actor uuid := escolar.require_platform_admin();
    v_name text := btrim(p_name);
    v_created uuid;
BEGIN
    IF p_request_id IS NULL OR p_owner_id IS NULL OR v_name IS NULL
        OR char_length(v_name) NOT BETWEEN 1 AND 120 THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Completa el nombre, propietario e identificador del negocio.';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM auth.users u WHERE u.id=p_owner_id
                   AND u.email IS NOT NULL AND u.email_confirmed_at IS NOT NULL) THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='El propietario debe tener un usuario de correo confirmado en Supabase.';
    END IF;
    INSERT INTO escolar.businesses(id,name) VALUES(p_request_id,v_name)
    ON CONFLICT (id) DO NOTHING RETURNING id INTO v_created;
    IF v_created IS NULL THEN
        IF EXISTS (SELECT 1 FROM escolar.businesses b JOIN escolar.members m ON m.business_id=b.id
                   WHERE b.id=p_request_id AND b.name=v_name AND b.sector='school_transport'
                   AND m.user_id=p_owner_id AND m.role='owner') THEN
            RETURN p_request_id;
        END IF;
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='El identificador del negocio ya se utilizo con otros datos.';
    END IF;
    INSERT INTO escolar.members(business_id,user_id,role) VALUES(v_created,p_owner_id,'owner');
    INSERT INTO escolar.audit_log(business_id,actor_id,event,entity_id)
        VALUES(v_created,v_actor,'platform_business_created',v_created);
    RETURN v_created;
END;
$fn$;

-- Explicitly generate the selected months of 2027. No existing rows are overwritten.
-- January is not charged automatically, nor is any other month.
CREATE OR REPLACE FUNCTION public.cuantoes_escolar_admin_schedule(
    p_business_id uuid,p_first date,p_last date
)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $fn$
DECLARE v_actor uuid := escolar.require_platform_admin(); v_count integer;
BEGIN
    IF p_business_id IS NULL OR p_first IS NULL OR p_last IS NULL
        OR NOT isfinite(p_first) OR NOT isfinite(p_last)
        OR extract(day FROM p_first) <> 1 OR extract(day FROM p_last) <> 1
        OR p_first < DATE '2027-01-01' OR p_last > DATE '2027-12-01' OR p_first > p_last THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Selecciona un rango mensual valido de 2027.';
    END IF;
    PERFORM 1 FROM escolar.businesses b WHERE b.id=p_business_id AND b.sector='school_transport' FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Transporte no encontrado.'; END IF;
    -- Detect inconsistent manually created rows, rather than silently changing them.
    IF EXISTS (SELECT 1 FROM escolar.subscriptions s WHERE s.business_id=p_business_id
               AND s.period BETWEEN p_first AND p_last AND s.amount <> 40000) THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Existen suscripciones con otro importe; revisalas antes de continuar.';
    END IF;
    WITH new_rows AS (
        INSERT INTO escolar.subscriptions(business_id,period,amount)
        SELECT p_business_id,g.month_start::date,40000
        FROM generate_series(p_first::timestamp,p_last::timestamp,interval '1 month') AS g(month_start)
        ON CONFLICT (business_id,period) DO NOTHING RETURNING period
    )
    INSERT INTO escolar.subscription_events(business_id,period,actor_id,action)
        SELECT p_business_id,n.period,v_actor,'scheduled' FROM new_rows n;
    GET DIAGNOSTICS v_count = ROW_COUNT;
    RETURN v_count;
END;
$fn$;

-- Manually confirm a subscription payment or undo a mistaken confirmation.
-- paid_at is the confirmation timestamp, not necessarily the bank settlement date.
-- A reversal requires a reason. Neither action changes any student's payments.
CREATE OR REPLACE FUNCTION public.cuantoes_escolar_admin_set_paid(
    p_business_id uuid,p_period date,p_paid boolean,p_note text DEFAULT NULL
)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $fn$
DECLARE
    v_actor uuid := escolar.require_platform_admin();
    v_note text := nullif(btrim(p_note),'');
    v_old timestamptz;
    v_new timestamptz;
BEGIN
    IF p_business_id IS NULL OR p_period IS NULL OR NOT isfinite(p_period)
        OR extract(day FROM p_period) <> 1 OR p_period NOT BETWEEN DATE '2027-01-01' AND DATE '2027-12-01'
        OR p_paid IS NULL OR char_length(v_note) > 500 THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Revisa los datos de la suscripcion.';
    END IF;
    IF NOT p_paid AND (v_note IS NULL OR char_length(v_note) < 3) THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Indica un motivo para revertir el pago.';
    END IF;
    PERFORM 1 FROM escolar.businesses b WHERE b.id=p_business_id AND b.sector='school_transport' FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Transporte no encontrado.'; END IF;
    SELECT s.paid_at INTO v_old FROM escolar.subscriptions s
        WHERE s.business_id=p_business_id AND s.period=p_period FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Primero genera la suscripcion de ese mes.'; END IF;
    IF (v_old IS NOT NULL) = p_paid THEN RETURN false; END IF;
    v_new := CASE WHEN p_paid THEN clock_timestamp() ELSE NULL END;
    UPDATE escolar.subscriptions s SET paid_at=v_new WHERE s.business_id=p_business_id AND s.period=p_period;
    INSERT INTO escolar.subscription_events(business_id,period,actor_id,action,old_paid_at,new_paid_at,note)
        VALUES(p_business_id,p_period,v_actor,CASE WHEN p_paid THEN 'paid' ELSE 'reopened' END,v_old,v_new,v_note);
    RETURN true;
END;
$fn$;

CREATE OR REPLACE FUNCTION public.cuantoes_escolar_admin_subscription_history(p_business_id uuid,p_period date)
RETURNS TABLE (action text, old_paid_at timestamptz, new_paid_at timestamptz, note text, created_at timestamptz)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $fn$
BEGIN
    PERFORM escolar.require_platform_admin();
    IF p_business_id IS NULL OR p_period IS NULL OR NOT isfinite(p_period)
        OR extract(day FROM p_period) <> 1 OR p_period NOT BETWEEN DATE '2027-01-01' AND DATE '2027-12-01' THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Selecciona un transporte y un mes de 2027.';
    END IF;
    RETURN QUERY SELECT e.action,e.old_paid_at,e.new_paid_at,e.note,e.created_at
        FROM escolar.subscription_events e WHERE e.business_id=p_business_id AND e.period=p_period
        ORDER BY e.id DESC;
END;
$fn$;

REVOKE ALL ON FUNCTION public.cuantoes_escolar_admin_access() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.cuantoes_escolar_admin_list(date) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.cuantoes_escolar_admin_create_business(uuid,text,uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.cuantoes_escolar_admin_schedule(uuid,date,date) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.cuantoes_escolar_admin_set_paid(uuid,date,boolean,text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.cuantoes_escolar_admin_subscription_history(uuid,date) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cuantoes_escolar_admin_access(),
    public.cuantoes_escolar_admin_list(date),
    public.cuantoes_escolar_admin_create_business(uuid,text,uuid),
    public.cuantoes_escolar_admin_schedule(uuid,date,date),
    public.cuantoes_escolar_admin_set_paid(uuid,date,boolean,text),
    public.cuantoes_escolar_admin_subscription_history(uuid,date) TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
