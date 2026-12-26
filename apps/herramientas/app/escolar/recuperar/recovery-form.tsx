'use client';

import { useEffect, useRef, useState, type FormEvent } from 'react';
import { createRecoveryClient } from '@/lib/supabase';

type Stage = 'loading' | 'request' | 'sent' | 'change' | 'done';
type Initial = { stage: 'request' | 'change'; message: string; account?: string };
const path = '/escolar/recuperar';
const invalidLink = 'El enlace no es válido, ya fue utilizado, venció o se abrió en otro navegador. Solicitá uno nuevo desde este mismo navegador.';
const genericSent = 'Si el correo corresponde a una cuenta habilitada y el servicio de correo puede entregarlo, recibirás un enlace para cambiar tu contraseña.';

export default function RecoveryForm() {
  const client = useRef<ReturnType<typeof createRecoveryClient> | null>(null);
  const initialization = useRef<Promise<Initial> | null>(null);
  const lock = useRef(false);
  const [stage, setStage] = useState<Stage>('loading');
  const [account, setAccount] = useState('');
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [repeat, setRepeat] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [cooldown, setCooldown] = useState(0);

  useEffect(() => {
    let alive = true;
    async function initialize(): Promise<Initial> {
      const url = new URL(window.location.href);
      const fragment = new URLSearchParams(url.hash.slice(1));
      const codes = url.searchParams.getAll('code');
      const failed = url.searchParams.has('error') || url.searchParams.has('error_code') || fragment.has('error') || fragment.has('error_code');
      const unexpected = Boolean(url.hash) || codes.length > 1;
      // Remove the code and any provider error details before displaying UI.
      if (url.search || url.hash) window.history.replaceState(window.history.state, '', path);
      if (failed || unexpected) return { stage: 'request', message: invalidLink };
      if (codes.length === 0) return { stage: 'request', message: '' };
      if (!codes[0]) return { stage: 'request', message: invalidLink };
      try {
        const sb = client.current ??= createRecoveryClient();
        const { data, error } = await sb.auth.exchangeCodeForSession(codes[0]);
        if (error || !data.session || !data.user) return { stage: 'request', message: invalidLink };
        // The verifier belongs exclusively to recovery requests on this route.
        // Confirm identity against Auth, not merely the cached session.
        const verified = await sb.auth.getUser();
        if (verified.error || !verified.data.user?.email || verified.data.user.id !== data.user.id) {
          await sb.auth.signOut({ scope: 'local' });
          return { stage: 'request', message: invalidLink };
        }
        return { stage: 'change', message: '', account: verified.data.user.email };
      } catch { return { stage: 'request', message: invalidLink }; }
    }
    // React Strict Mode can run this effect twice in development; a PKCE code
    // may only be exchanged once. Keep the single promise across both runs.
    initialization.current ??= initialize().catch(() => ({ stage: 'request', message: invalidLink }));
    void initialization.current.then(result => {
      if (!alive) return;
      setStage(result.stage); setError(result.message); setAccount(result.account ?? '');
    });
    return () => { alive = false; };
  }, []);

  useEffect(() => {
    if (cooldown <= 0) return;
    const timer = window.setTimeout(() => setCooldown(n => Math.max(0, n - 1)), 1000);
    return () => window.clearTimeout(timer);
  }, [cooldown]);

  async function request(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (lock.current || cooldown > 0) return;
    lock.current = true; setBusy(true); setError('');
    try {
      const sb = client.current ??= createRecoveryClient();
      await sb.auth.resetPasswordForEmail(email.trim(), {
        redirectTo: `${window.location.origin}${path}`,
      });
      // Do not distinguish an existing address from an unknown one in UI.
      // The generic result also covers email-delivery errors without exposing
      // provider details. Network/configuration problems can be retried later.
      setStage('sent'); setCooldown(60);

    } catch {
      // Use the same outcome for thrown provider/network errors as for a
      // successful request; do not disclose account existence.
      setStage('sent'); setCooldown(60);
    } finally { lock.current = false; setBusy(false); }
  }

  async function change(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (lock.current || stage !== 'change' || !client.current) return;
    if (password.length < 12) { setError('Elegí una contraseña de al menos 12 caracteres.'); return; }
    if (password !== repeat) { setError('Las contraseñas no coinciden.'); return; }
    lock.current = true; setBusy(true); setError('');
    try {
      const sb = client.current;
      const verified = await sb.auth.getUser();
      if (verified.error || !verified.data.user?.email || verified.data.user.email !== account) {
        setPassword(''); setRepeat(''); setAccount(''); setStage('request'); setError(invalidLink); return;
      }
      const { error } = await sb.auth.updateUser({ password });
      if (error) {
        setError('No pudimos confirmar el cambio. Elegí una contraseña nueva que cumpla los requisitos de seguridad, o solicitá otro enlace si venció.');
        return;
      }
      setPassword(''); setRepeat(''); setAccount(''); setStage('done');
      // The update succeeded even if closing the temporary session fails.
      // Returning to the login page discards this in-memory client.
      try { await sb.auth.signOut({ scope: 'local' }); } catch { /* no credentials logged */ }
    } catch { setError('No pudimos confirmar el cambio. Volvé a intentar o solicitá un enlace nuevo.'); }
    finally { lock.current = false; setBusy(false); }
  }

  return <div className="shell">
    <header className="top"><div className="top-inner"><div className="brand" aria-label="CuantoEs Escolar"><span className="brand-icon">Gs.</span><span>Cuanto<strong>Es</strong><small>Escolar</small></span></div></div></header>
    <main className="center"><section className="card login" style={{width: 'min(100%, 440px)', overflowWrap: 'anywhere'}}>
      <span className="eyebrow">ACCESO DE TRANSPORTISTAS</span>
      <h2>{stage === 'change' ? 'Elegí una nueva contraseña' : stage === 'done' ? 'Contraseña actualizada' : 'Recuperar contraseña'}</h2>
      {stage === 'loading' && <p role="status">Verificando acceso…</p>}
      {stage === 'request' && <><p className="muted">Ingresá el correo de tu cuenta. Te enviaremos un enlace privado para recuperar el acceso.</p><form onSubmit={request}>
        <label htmlFor="recovery-email">Correo electrónico</label><input id="recovery-email" type="email" autoComplete="email" value={email} onChange={e => setEmail(e.target.value)} required disabled={busy} maxLength={254}/>
        <button className="primary full" disabled={busy || cooldown > 0}>{busy ? 'Solicitando…' : cooldown > 0 ? `Reintentar en ${cooldown} s` : 'Enviar enlace de recuperación'}</button>
      </form><p className="note">Abrí el enlace en este mismo navegador y dispositivo. Si usás incógnito, mantené la ventana abierta.</p></>}
      {stage === 'sent' && <><p className="success-message" role="status">{genericSent}</p><p className="muted">Revisá también correo no deseado. Si no llega, contactá con CuantoEs o reintentá más tarde. Abrí el enlace en este mismo navegador y dispositivo; podés copiarlo desde tu correo si se abrió en otro.</p><button type="button" className="secondary full" disabled={busy || cooldown > 0} onClick={() => {setStage('request'); setError('');}}>{cooldown > 0 ? `Nueva solicitud en ${cooldown} s` : 'Solicitar otro enlace'}</button></>}
      {stage === 'change' && <><p className="muted">Cuenta verificada: <strong>{account}</strong></p><p className="muted">Usá una contraseña única de al menos 12 caracteres.</p><form onSubmit={change}>
        <label htmlFor="new-password">Nueva contraseña</label><input id="new-password" type="password" autoComplete="new-password" minLength={12} value={password} onChange={e => setPassword(e.target.value)} required disabled={busy}/>
        <label htmlFor="repeat-password">Confirmar contraseña</label><input id="repeat-password" type="password" autoComplete="new-password" minLength={12} value={repeat} onChange={e => setRepeat(e.target.value)} required disabled={busy}/>
        <button className="primary full" disabled={busy}>{busy ? 'Guardando…' : 'Cambiar contraseña'}</button>
      </form><p className="note">Al cambiar tu contraseña no se modifican las mensualidades ni las tarjetas de las familias.</p></>}
      {stage === 'done' && <p className="success-message" role="status">Tu contraseña fue actualizada. Volvé a iniciar sesión con tu nueva contraseña.</p>}
      {error && <p className="error" role="alert">{error}</p>}
      <p className="note"><a href={stage === 'change' ? path : '/escolar'} style={{color: 'var(--blue-dark)', fontWeight: 700}}>{stage === 'change' ? 'Cancelar y solicitar otro enlace' : 'Volver al inicio de sesión'}</a></p>
    </section></main>
    <footer><span>CuantoEs.com.py · Paraguay</span><span>CuantoEs Escolar · 2027</span></footer>
  </div>;
}
