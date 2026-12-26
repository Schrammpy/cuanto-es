-- CuantoEs Escolar / Entrega 11A. Requires 05A, 07A and 10A already applied.
-- Execute the complete file as postgres in Supabase SQL Editor.
-- No existing RPC, table, policy, or data is changed by this migration.
BEGIN;

-- Both existing operations use the same business write lock and authorization.
-- Do not catch issuance errors: the transaction must also undo any revocation.
CREATE FUNCTION public.cuantoes_escolar_reset_parent_access(
    p_business_id uuid,
    p_student_id uuid
)
RETURNS TABLE (invitation_token text, expires_at timestamptz, revoked_count integer)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $fn$
DECLARE
    v_actor uuid;
    v_count integer;
    v_token text;
    v_expires timestamptz;
BEGIN
    v_actor := escolar.require_payment_member(p_business_id,true,false);

    -- Revoke all previous sessions and outstanding invitations of this student.
    -- Reuse the existing tenant-scoped, audited RPC.
    v_count := public.cuantoes_escolar_revoke_parent_access(p_business_id,p_student_id);

    -- Issue a new invitation for the current guardian. This RPC rejects inactive
    -- or missing students. Any failure rolls back the previous revocation too.
    SELECT i.invitation_token,i.expires_at INTO STRICT v_token,v_expires
    FROM public.cuantoes_escolar_issue_parent_invite(p_business_id,p_student_id) i;

    IF v_token IS NULL OR v_token !~ '^[0-9a-f]{64}$' OR v_expires IS NULL OR v_expires <= now() THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='No se pudo generar un nuevo acceso.';
    END IF;

    -- Keep an explicit reset event, with no token, hash, or contact data in audit.
    INSERT INTO escolar.audit_log(business_id,actor_id,event,entity_id,details)
    VALUES(p_business_id,v_actor,'parent_access_reset',p_student_id,
        jsonb_build_object('revoked_count',v_count));

    RETURN QUERY SELECT v_token,v_expires,v_count;
END;
$fn$;

REVOKE ALL ON FUNCTION public.cuantoes_escolar_reset_parent_access(uuid,uuid)
    FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.cuantoes_escolar_reset_parent_access(uuid,uuid)
    TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
