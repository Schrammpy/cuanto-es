-- CuantoEs Escolar / Entrega 05A. Requires 01, 02v2, 03A and 04A.
-- Run as postgres in SQL Editor. Keep escolar outside the exposed schemas.
BEGIN;

CREATE TABLE IF NOT EXISTS escolar.parent_access (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    business_id uuid NOT NULL,
    student_id uuid NOT NULL,
    customer_id uuid NOT NULL,
    invitation_hash bytea NOT NULL UNIQUE CHECK (octet_length(invitation_hash) = 32),
    invitation_expires_at timestamptz NOT NULL,
    issued_by uuid NOT NULL REFERENCES auth.users(id),
    created_at timestamptz NOT NULL DEFAULT now(),
    redeemed_at timestamptz,
    session_hash bytea UNIQUE CHECK (session_hash IS NULL OR octet_length(session_hash) = 32),
    session_expires_at timestamptz,
    revoked_at timestamptz,
    FOREIGN KEY (business_id, student_id) REFERENCES escolar.students(business_id, id),
    FOREIGN KEY (business_id, customer_id) REFERENCES escolar.customers(business_id, id),
    CHECK ((redeemed_at IS NULL AND session_hash IS NULL AND session_expires_at IS NULL)
        OR (redeemed_at IS NOT NULL AND session_hash IS NOT NULL AND session_expires_at IS NOT NULL))
);
CREATE INDEX IF NOT EXISTS escolar_parent_access_student_idx
    ON escolar.parent_access(business_id, student_id) WHERE revoked_at IS NULL;

CREATE TABLE IF NOT EXISTS escolar.review_requests (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    business_id uuid NOT NULL,
    student_id uuid NOT NULL,
    installment_id uuid NOT NULL,
    customer_id uuid NOT NULL,
    request_id uuid NOT NULL,
    reason text NOT NULL CHECK (reason IN ('missing_payment','incorrect_amount','wrong_payment','other')),
    reported_amount bigint CHECK (reported_amount BETWEEN 0 AND 100000000),
    note text NOT NULL DEFAULT '' CHECK (char_length(note) <= 500),
    status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','resolved','not_verified')),
    created_at timestamptz NOT NULL DEFAULT now(),
    response text CHECK (char_length(response) BETWEEN 3 AND 500),
    resolved_at timestamptz,
    resolved_by uuid REFERENCES auth.users(id),
    FOREIGN KEY (business_id, student_id) REFERENCES escolar.students(business_id,id),
    FOREIGN KEY (business_id, installment_id) REFERENCES escolar.installments(business_id,id),
    FOREIGN KEY (business_id, customer_id) REFERENCES escolar.customers(business_id,id),
    UNIQUE (business_id, student_id, customer_id, request_id),
    CHECK ((status = 'pending' AND response IS NULL AND resolved_at IS NULL AND resolved_by IS NULL)
        OR (status <> 'pending' AND response IS NOT NULL AND resolved_at IS NOT NULL AND resolved_by IS NOT NULL))
);
CREATE UNIQUE INDEX IF NOT EXISTS escolar_review_one_pending_idx
    ON escolar.review_requests(business_id, installment_id) WHERE status = 'pending';
CREATE INDEX IF NOT EXISTS escolar_review_student_idx
    ON escolar.review_requests(business_id, student_id, installment_id, created_at DESC);
CREATE INDEX IF NOT EXISTS escolar_review_business_status_idx
    ON escolar.review_requests(business_id, status, created_at DESC);

ALTER TABLE escolar.parent_access ENABLE ROW LEVEL SECURITY;
ALTER TABLE escolar.review_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON escolar.parent_access, escolar.review_requests FROM PUBLIC, anon, authenticated, service_role;

-- Tokens are 64 lowercase hexadecimal characters. Store SHA-256 digests only.
CREATE OR REPLACE FUNCTION escolar.parent_token_hash(p_token text)
RETURNS bytea LANGUAGE sql IMMUTABLE STRICT SECURITY INVOKER SET search_path = ''
AS $fn$
    SELECT CASE WHEN octet_length(p_token) = 64 AND p_token ~ '^[0-9a-f]{64}$'
                THEN pg_catalog.sha256(pg_catalog.convert_to(p_token,'UTF8')) ELSE NULL END;
$fn$;
REVOKE ALL ON FUNCTION escolar.parent_token_hash(text) FROM PUBLIC, anon, authenticated, service_role;

-- A member issues an invitation for exactly one student and the current guardian.
-- Reissuing invalidates unused invitations; already redeemed devices stay active.
CREATE OR REPLACE FUNCTION public.cuantoes_escolar_issue_parent_invite(p_business_id uuid, p_student_id uuid)
RETURNS TABLE (invitation_token text, expires_at timestamptz)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $fn$
DECLARE
    v_actor uuid;
    v_customer uuid;
    v_id uuid;
    v_token text;
    v_expires timestamptz := now() + interval '7 days';
BEGIN
    v_actor := escolar.require_payment_member(p_business_id,true,false);
    SELECT s.customer_id INTO v_customer FROM escolar.students s
    WHERE s.business_id = p_business_id AND s.id = p_student_id AND s.active;
    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Alumno no disponible.';
    END IF;
    UPDATE escolar.parent_access a SET revoked_at = now()
    WHERE a.business_id = p_business_id AND a.student_id = p_student_id
      AND a.redeemed_at IS NULL AND a.revoked_at IS NULL;
    v_token := replace(gen_random_uuid()::text,'-','') || replace(gen_random_uuid()::text,'-','');
    INSERT INTO escolar.parent_access (business_id,student_id,customer_id,invitation_hash,invitation_expires_at,issued_by)
    VALUES (p_business_id,p_student_id,v_customer,escolar.parent_token_hash(v_token),v_expires,v_actor)
    RETURNING id INTO v_id;
    INSERT INTO escolar.audit_log (business_id,actor_id,event,entity_id)
    VALUES (p_business_id,v_actor,'parent_invite_issued',v_id);
    RETURN QUERY SELECT v_token, v_expires;
END;
$fn$;

-- Revoke every invitation and session for one student. An owner or operator can do this.
CREATE OR REPLACE FUNCTION public.cuantoes_escolar_revoke_parent_access(p_business_id uuid, p_student_id uuid)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $fn$
DECLARE v_actor uuid; v_count integer;
BEGIN
    v_actor := escolar.require_payment_member(p_business_id,true,false);
    IF NOT EXISTS (SELECT 1 FROM escolar.students s WHERE s.business_id = p_business_id AND s.id = p_student_id) THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Alumno no disponible.';
    END IF;
    UPDATE escolar.parent_access a SET revoked_at = now()
    WHERE a.business_id = p_business_id AND a.student_id = p_student_id AND a.revoked_at IS NULL;
    GET DIAGNOSTICS v_count = ROW_COUNT;
    IF v_count > 0 THEN
        INSERT INTO escolar.audit_log (business_id,actor_id,event,entity_id)
        VALUES (p_business_id,v_actor,'parent_access_revoked',p_student_id);
    END IF;
    RETURN v_count;
END;
$fn$;

-- Return access status without exposing secrets or internal hashes.
CREATE OR REPLACE FUNCTION public.cuantoes_escolar_parent_access_status(p_business_id uuid,p_student_id uuid)
RETURNS TABLE (pending_invitation boolean, active_sessions bigint, next_session_expiry timestamptz)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $fn$
BEGIN
    PERFORM escolar.require_payment_member(p_business_id,false,false);
    IF NOT EXISTS (SELECT 1 FROM escolar.students s WHERE s.business_id = p_business_id AND s.id = p_student_id) THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Alumno no disponible.';
    END IF;
    RETURN QUERY
    SELECT coalesce(bool_or(a.redeemed_at IS NULL AND a.invitation_expires_at > now()),false),
           count(*) FILTER (WHERE a.session_expires_at > now()),
           min(a.session_expires_at) FILTER (WHERE a.session_expires_at > now())
    FROM escolar.parent_access a
    JOIN escolar.students s ON s.business_id = a.business_id AND s.id = a.student_id AND s.customer_id = a.customer_id
    WHERE a.business_id = p_business_id AND a.student_id = p_student_id AND a.revoked_at IS NULL;
END;
$fn$;

-- Exchange the one-time invitation for a different, cryptographically random session token.
-- The caller (future Next.js server) generates the session token with 32 random bytes.
-- Same invitation + same session token can be retried, but not with another token.
CREATE OR REPLACE FUNCTION public.cuantoes_escolar_redeem_parent_invite(p_invitation_token text,p_session_token text)
RETURNS timestamptz LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $fn$
DECLARE
    v_inv bytea := escolar.parent_token_hash(p_invitation_token);
    v_session bytea := escolar.parent_token_hash(p_session_token);
    v_business uuid;
    v_row escolar.parent_access%ROWTYPE;
    v_expiry timestamptz := now() + interval '365 days';
BEGIN
    IF v_inv IS NULL OR v_session IS NULL OR v_inv = v_session THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Invitacion no disponible. Solicita un nuevo acceso.';
    END IF;
    SELECT a.business_id INTO v_business FROM escolar.parent_access a WHERE a.invitation_hash = v_inv;
    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Invitacion no disponible. Solicita un nuevo acceso.';
    END IF;
    -- Same lock order as staff operations, followed by a fresh authorization check.
    PERFORM 1 FROM escolar.businesses b WHERE b.id = v_business FOR UPDATE OF b;
    SELECT a.* INTO v_row FROM escolar.parent_access a
    JOIN escolar.students s ON s.business_id = a.business_id AND s.id = a.student_id AND s.customer_id = a.customer_id
    WHERE a.business_id = v_business AND a.invitation_hash = v_inv AND a.revoked_at IS NULL;
    IF NOT FOUND OR v_row.invitation_expires_at <= now() THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Invitacion no disponible. Solicita un nuevo acceso.';
    END IF;
    IF v_row.redeemed_at IS NOT NULL THEN
        IF v_row.session_hash = v_session AND v_row.session_expires_at > now() THEN
            RETURN v_row.session_expires_at;
        END IF;
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Invitacion no disponible. Solicita un nuevo acceso.';
    END IF;
    UPDATE escolar.parent_access a SET redeemed_at = now(), session_hash = v_session, session_expires_at = v_expiry
    WHERE a.id = v_row.id;
    INSERT INTO escolar.audit_log (business_id,event,entity_id)
    VALUES (v_business,'parent_invite_redeemed',v_row.id);
    RETURN v_expiry;
END;
$fn$;

-- Every parent request derives its scope from the secret and rechecks revocation,
-- expiry and current guardian association. No student/business ID from the client is trusted.
CREATE OR REPLACE FUNCTION escolar.require_parent_session(p_token text,p_write boolean)
RETURNS escolar.parent_access LANGUAGE plpgsql SECURITY INVOKER SET search_path = ''
AS $fn$
DECLARE v_hash bytea := escolar.parent_token_hash(p_token); v_row escolar.parent_access%ROWTYPE;
BEGIN
    SELECT a.* INTO v_row FROM escolar.parent_access a
    JOIN escolar.students s ON s.business_id = a.business_id AND s.id = a.student_id AND s.customer_id = a.customer_id
    WHERE a.session_hash = v_hash AND a.revoked_at IS NULL AND a.session_expires_at > now();
    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Acceso no disponible. Solicita una nueva invitacion.';
    END IF;
    IF p_write THEN
        PERFORM 1 FROM escolar.businesses b WHERE b.id = v_row.business_id FOR UPDATE OF b;
        SELECT a.* INTO v_row FROM escolar.parent_access a
        JOIN escolar.students s ON s.business_id = a.business_id AND s.id = a.student_id AND s.customer_id = a.customer_id
        WHERE a.session_hash = v_hash AND a.revoked_at IS NULL AND a.session_expires_at > now();
        IF NOT FOUND THEN
            RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Acceso no disponible. Solicita una nueva invitacion.';
        END IF;
    END IF;
    RETURN v_row;
END;
$fn$;
REVOKE ALL ON FUNCTION escolar.require_parent_session(text,boolean) FROM PUBLIC, anon, authenticated, service_role;

-- Private annual card. Only minimal student identity, installment amounts and the
-- allocations belonging to that student are returned, not internal actor IDs or notes.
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

-- Parents can request review, never register or reverse a payment.
CREATE OR REPLACE FUNCTION public.cuantoes_escolar_parent_request_review(
    p_session_token text,p_installment_id uuid,p_reason text,p_reported_amount bigint,p_note text,p_request_id uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $fn$
DECLARE
    v_access escolar.parent_access%ROWTYPE;
    v_note text := btrim(coalesce(p_note,''));
    v_existing escolar.review_requests%ROWTYPE;
    v_id uuid;
BEGIN
    v_access := escolar.require_parent_session(p_session_token,true);
    IF NOT EXISTS (SELECT 1 FROM escolar.installments i JOIN escolar.contracts k
        ON k.business_id = i.business_id AND k.id = i.contract_id
        WHERE i.business_id = v_access.business_id AND k.student_id = v_access.student_id AND i.id = p_installment_id) THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Cuota no disponible.';
    END IF;
    IF p_request_id IS NULL OR p_reason IS NULL OR p_reason NOT IN ('missing_payment','incorrect_amount','wrong_payment','other')
       OR char_length(v_note) > 500
       OR (p_reason = 'missing_payment' AND (p_reported_amount IS NULL OR p_reported_amount NOT BETWEEN 1 AND 100000000))
       OR (p_reason = 'incorrect_amount' AND (p_reported_amount IS NULL OR p_reported_amount NOT BETWEEN 0 AND 100000000))
       OR (p_reason IN ('wrong_payment','other') AND (p_reported_amount IS NOT NULL OR char_length(v_note) < 3)) THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Revisa el motivo, importe y comentario de la solicitud.';
    END IF;
    SELECT r.* INTO v_existing FROM escolar.review_requests r WHERE r.business_id = v_access.business_id
      AND r.student_id = v_access.student_id AND r.customer_id = v_access.customer_id AND r.request_id = p_request_id;
    IF FOUND THEN
        IF v_existing.installment_id IS DISTINCT FROM p_installment_id OR v_existing.reason IS DISTINCT FROM p_reason
            OR v_existing.reported_amount IS DISTINCT FROM p_reported_amount OR v_existing.note IS DISTINCT FROM v_note THEN
            RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Identificador de solicitud ya utilizado.';
        END IF;
        RETURN v_existing.id;
    END IF;
    IF EXISTS (SELECT 1 FROM escolar.review_requests r WHERE r.business_id = v_access.business_id
        AND r.installment_id = p_installment_id AND r.status = 'pending') THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Ya existe una solicitud pendiente para esta cuota.';
    END IF;
    IF (SELECT count(*) FROM escolar.review_requests r WHERE r.business_id = v_access.business_id
        AND r.student_id = v_access.student_id AND r.installment_id = p_installment_id
        AND r.created_at >= now() - interval '24 hours') >= 5 THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Limite diario de solicitudes alcanzado para esta cuota.';
    END IF;
    INSERT INTO escolar.review_requests (business_id,student_id,installment_id,customer_id,request_id,reason,reported_amount,note)
    VALUES (v_access.business_id,v_access.student_id,p_installment_id,v_access.customer_id,p_request_id,p_reason,p_reported_amount,v_note)
    RETURNING id INTO v_id;
    INSERT INTO escolar.audit_log (business_id,event,entity_id) VALUES (v_access.business_id,'parent_review_requested',v_id);
    RETURN v_id;
END;
$fn$;

-- Transportist inbox; no automatic payment changes. Staff use existing audited payment RPCs.
CREATE OR REPLACE FUNCTION public.cuantoes_escolar_list_reviews(p_business_id uuid,p_status text DEFAULT 'pending')
RETURNS TABLE (review_id uuid,student_id uuid,student_name text,customer_name text,installment_id uuid,period date,
    reason text,reported_amount bigint,note text,status text,created_at timestamptz,response text,resolved_at timestamptz)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $fn$
BEGIN
    PERFORM escolar.require_payment_member(p_business_id,false,false);
    IF p_status IS NULL OR p_status NOT IN ('pending','resolved','not_verified','all') THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Estado no valido.';
    END IF;
    RETURN QUERY SELECT r.id,s.id,s.name,c.name,i.id,i.period,r.reason,r.reported_amount,r.note,r.status,r.created_at,r.response,r.resolved_at
    FROM escolar.review_requests r
    JOIN escolar.students s ON s.business_id = r.business_id AND s.id = r.student_id
    JOIN escolar.customers c ON c.business_id = r.business_id AND c.id = r.customer_id
    JOIN escolar.installments i ON i.business_id = r.business_id AND i.id = r.installment_id
    WHERE r.business_id = p_business_id AND (p_status = 'all' OR r.status = p_status)
    ORDER BY (r.status = 'pending') DESC,r.created_at DESC,r.id LIMIT 200;
END;
$fn$;

CREATE OR REPLACE FUNCTION public.cuantoes_escolar_resolve_review(p_business_id uuid,p_review_id uuid,p_status text,p_response text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $fn$
DECLARE v_actor uuid; v_response text := btrim(coalesce(p_response,'')); v_old escolar.review_requests%ROWTYPE;
BEGIN
    v_actor := escolar.require_payment_member(p_business_id,true,false);
    IF p_status IS NULL OR p_status NOT IN ('resolved','not_verified') OR char_length(v_response) NOT BETWEEN 3 AND 500 THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Indica un resultado y una respuesta de 3 a 500 caracteres.';
    END IF;
    SELECT r.* INTO v_old FROM escolar.review_requests r WHERE r.business_id = p_business_id AND r.id = p_review_id FOR UPDATE OF r;
    IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Solicitud no disponible.'; END IF;
    IF v_old.status <> 'pending' THEN
        IF v_old.status = p_status AND v_old.response = v_response THEN RETURN v_old.id; END IF;
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'La solicitud ya fue atendida.';
    END IF;
    UPDATE escolar.review_requests r SET status = p_status,response = v_response,resolved_at = now(),resolved_by = v_actor
    WHERE r.business_id = p_business_id AND r.id = p_review_id;
    INSERT INTO escolar.audit_log (business_id,actor_id,event,entity_id) VALUES (p_business_id,v_actor,'parent_review_answered',p_review_id);
    RETURN p_review_id;
END;
$fn$;

-- No default PUBLIC EXECUTE. Only the three bearer-authenticated RPCs are exposed to anon.
REVOKE ALL ON FUNCTION public.cuantoes_escolar_issue_parent_invite(uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.cuantoes_escolar_revoke_parent_access(uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.cuantoes_escolar_parent_access_status(uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.cuantoes_escolar_redeem_parent_invite(text,text) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.cuantoes_escolar_parent_card(text,integer) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.cuantoes_escolar_parent_request_review(text,uuid,text,bigint,text,uuid) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.cuantoes_escolar_list_reviews(uuid,text) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.cuantoes_escolar_resolve_review(uuid,uuid,text,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.cuantoes_escolar_issue_parent_invite(uuid,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cuantoes_escolar_revoke_parent_access(uuid,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cuantoes_escolar_parent_access_status(uuid,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cuantoes_escolar_list_reviews(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cuantoes_escolar_resolve_review(uuid,uuid,text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cuantoes_escolar_redeem_parent_invite(text,text) TO anon;
GRANT EXECUTE ON FUNCTION public.cuantoes_escolar_parent_card(text,integer) TO anon;
GRANT EXECUTE ON FUNCTION public.cuantoes_escolar_parent_request_review(text,uuid,text,bigint,text,uuid) TO anon;
NOTIFY pgrst,'reload schema';
COMMIT;
