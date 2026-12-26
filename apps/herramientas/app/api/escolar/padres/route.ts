import { createHash, randomBytes } from 'node:crypto';
import { NextRequest, NextResponse } from 'next/server';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';
const COOKIE = 'ce_escolar_parent';
const PENDING = 'ce_escolar_parent_attempt';
const token = (v: unknown): v is string => typeof v === 'string' && /^[a-f0-9]{64}$/.test(v);
const uuid = (v: unknown): v is string => typeof v === 'string' && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v);
const cookieOptions = { httpOnly: true, secure: process.env.NODE_ENV === 'production', sameSite: 'strict' as const, path: '/api/escolar/padres' };
function reply(data: unknown, status = 200) {
  return NextResponse.json(data, { status, headers: { 'Cache-Control': 'private, no-store, max-age=0', 'Referrer-Policy': 'no-referrer', 'X-Robots-Tag': 'noindex, nofollow, noarchive' } });
}
function failure(message: string, status: number) { return reply({ error: message }, status); }
class RpcError extends Error { constructor(public code: string) { super('RPC error'); } }
async function rpc(name: string, args: Record<string, unknown>) {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const key = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  if (!url || !key || key.startsWith('sb_secret_')) throw new Error('configuration');
  if (key.split('.').length === 3 && JSON.parse(Buffer.from(key.split('.')[1], 'base64url').toString()).role !== 'anon') throw new Error('configuration');
  const headers: Record<string,string> = { apikey: key, 'Content-Type': 'application/json' };
  if (key.split('.').length === 3) headers.Authorization = `Bearer ${key}`;
  const res = await fetch(`${url.replace(/\/$/, '')}/rest/v1/rpc/${name}`, { method: 'POST', headers, body: JSON.stringify(args), cache: 'no-store', signal: AbortSignal.timeout(15000) });
  const data = await res.json();
  if (!res.ok) throw new RpcError(typeof data?.code === 'string' ? data.code : 'API');
  return data;
}
export async function POST(req: NextRequest) {
  // Same-origin browser requests only. No CORS; no credentials accepted from query strings.
  const origin = req.headers.get('origin');
  if (!origin || origin !== req.nextUrl.origin || !req.headers.get('content-type')?.startsWith('application/json')) return failure('Solicitud no permitida.', 403);
  let body: Record<string, unknown>;
  try { const raw = await req.text(); if (raw.length > 4096) return failure('Solicitud demasiado extensa.', 413); body = JSON.parse(raw); if (!body || typeof body !== 'object' || Array.isArray(body)) throw new Error(); } catch { return failure('Solicitud inválida.', 400); }
  const action = body.action;
  try {
    if (action === 'prepare' || action === 'activate') {
      if (!token(body.invitation)) return failure('Invitación inválida.', 400);
      const hash = createHash('sha256').update(body.invitation).digest('hex');
      const prior = req.cookies.get(PENDING)?.value?.split('.') ?? [];
      const prepared = prior[0] === hash && token(prior[1]) ? prior[1] : null;
      if (action === 'prepare') {
        const res = reply({ ok: true });
        res.cookies.set(PENDING, `${hash}.${prepared ?? randomBytes(32).toString('hex')}`, { ...cookieOptions, maxAge: 900 });
        return res;
      }
      if (!prepared) return failure('Volvé a intentar la activación.', 409);
      const expires = await rpc('cuantoes_escolar_redeem_parent_invite', { p_invitation_token: body.invitation, p_session_token: prepared });
      const seconds = Math.min(365 * 86400, Math.floor((Date.parse(String(expires)) - Date.now()) / 1000));
      if (!Number.isFinite(seconds) || seconds <= 0) throw new Error('expiry');
      const res = reply({ ok: true });
      res.cookies.set(COOKIE, prepared, { ...cookieOptions, maxAge: seconds });
      // Retain the short-lived attempt cookie so a lost response can be retried with the same token.
      return res;
    }
    if (action === 'logout') {
      const res = reply({ ok: true });
      for (const name of [COOKIE,PENDING]) res.cookies.set(name, '', { ...cookieOptions, maxAge: 0 });
      return res;
    }
    if (action !== 'card' && action !== 'review') return failure('Operación no disponible.', 400);
    const session = req.cookies.get(COOKIE)?.value;
    if (!token(session)) return failure('Necesitás una invitación de tu transportista.', 401);
    if (action === 'card') {
      if (typeof body.year !== 'number' || !Number.isInteger(body.year) || body.year < 2020 || body.year > 2100) return failure('Seleccioná un año válido.', 400);
      return reply(await rpc('cuantoes_escolar_parent_card', { p_session_token: session, p_year: body.year }));
    }
    const { installment, reason, amount, note, requestId } = body;
    if (!uuid(installment) || !uuid(requestId) || typeof reason !== 'string' || !['missing_payment','incorrect_amount','wrong_payment','other'].includes(reason) || typeof note !== 'string' || note.trim().length > 500) return failure('Revisá los datos de la solicitud.', 400);
    const monetary = reason === 'missing_payment' || reason === 'incorrect_amount';
    if (monetary ? (typeof amount !== 'number' || !Number.isSafeInteger(amount) || amount < (reason === 'missing_payment' ? 1 : 0) || amount > 100000000) : (amount !== null || note.trim().length < 3)) return failure('Revisá el importe o comentario.', 400);
    const id = await rpc('cuantoes_escolar_parent_request_review', { p_session_token: session, p_installment_id: installment, p_reason: reason, p_reported_amount: amount, p_note: note.trim(), p_request_id: requestId });
    return reply({ id });
  } catch (e) {
    // Log only controlled diagnostic fields; never log tokens, URLs or credentials.
    const cause = e instanceof Error ? e.cause : undefined;
    const causeCode = cause && typeof cause === 'object' && 'code' in cause
      && typeof cause.code === 'string' && /^[A-Z0-9_]{1,64}$/.test(cause.code)
      ? cause.code : null;
    console.error('[Escolar Padres]', {
      action: typeof action === 'string' && ['prepare', 'activate', 'card', 'review', 'logout'].includes(action) ? action : 'unknown',
      error: e instanceof Error ? e.name : 'Unknown',
      code: e instanceof RpcError && /^[A-Z0-9_]{1,64}$/.test(e.code) ? e.code : null,
      causeCode,
    });
    if (e instanceof RpcError && e.code === '42501') return failure(action === 'activate' ? 'Invitación vencida, revocada o utilizada. Pedí un nuevo acceso.' : 'Acceso no disponible. Consultá con tu transportista.', 401);
    if (e instanceof RpcError && (e.code === '22023' || e.code === '23505')) return failure('La operación no está disponible o ya existe una solicitud pendiente. Actualizá la tarjeta y revisá los datos.', 422);
    return failure('No pudimos confirmar la operación. Revisá tu conexión y reintentá.', 503);
  }
}
