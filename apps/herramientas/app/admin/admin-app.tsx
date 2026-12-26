'use client';

import { useEffect, useRef, useState, type FormEvent } from 'react';
import type { Session } from '@supabase/supabase-js';
import { getBrowserClient } from '@/lib/supabase';
import styles from './admin.module.css';

type Row = {
  business_id: string;
  business_name: string;
  owner_emails: string[];
  active_students: number;
  period: string;
  subscription_amount: number | null;
  subscription_paid_at: string | null;
  subscription_status: 'not_scheduled' | 'pending' | 'paid';
};
type History = {
  action: 'scheduled' | 'paid' | 'reopened';
  old_paid_at: string | null;
  new_paid_at: string | null;
  note: string | null;
  created_at: string;
};
type Action = 'create' | 'schedule' | 'paid' | 'reopen' | 'history';
type Panel = { action: 'create' } | { action: Exclude<Action, 'create'>; row: Row; period: string };
const months = Array.from({ length: 12 }, (_, i) => `2027-${String(i + 1).padStart(2, '0')}`);
const money = (n: number) => `Gs. ${new Intl.NumberFormat('es-PY', { maximumFractionDigits: 0 }).format(n)}`;
const labelMonth = (p: string) => new Intl.DateTimeFormat('es-PY', { month: 'long', year: 'numeric', timeZone: 'UTC' }).format(new Date(`${p}-01T12:00:00Z`));
const dateTime = (value: string) => new Intl.DateTimeFormat('es-PY', { dateStyle: 'short', timeStyle: 'short', timeZone: 'America/Asuncion' }).format(new Date(value));
const statusText: Record<Row['subscription_status'], string> = { not_scheduled: 'Sin generar', pending: 'Pendiente', paid: 'Pagada' };
const eventText: Record<History['action'], string> = { scheduled: 'Suscripción generada', paid: 'Pago confirmado', reopened: 'Pago revertido' };
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const errorText = (e: unknown) => {
  const err = e as { code?: string; message?: string } | null;
  if (err?.code === '42501') return 'Acceso reservado a administradores de CuantoEs. Verificá tu autorización.';
  if (err?.code === '22023' && err.message) return err.message;
  return `No pudimos confirmar la operación${err?.code ? ` (${err.code})` : ''}. Verificá el estado antes de reintentar.`;
};
function Brand() {
  return <div className="brand" aria-label="CuantoEs Herramientas"><span className="brand-icon">Gs.</span><span>Cuanto<strong>Es</strong><small>Administración</small></span></div>;
}
function MonthSelect({ id, value, onChange, disabled = false }: { id: string; value: string; onChange: (v: string) => void; disabled?: boolean }) {
  return <select id={id} value={value} onChange={e => onChange(e.target.value)} disabled={disabled}>{months.map(m => <option key={m} value={m}>{labelMonth(m)}</option>)}</select>;
}

export default function AdminApp() {
  const [session, setSession] = useState<Session | null>(null);
  const [ready, setReady] = useState(false);
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [authError, setAuthError] = useState('');
  const [authBusy, setAuthBusy] = useState(false);
  const [configError, setConfigError] = useState('');
  const authLock = useRef(false);
  useEffect(() => {
    let alive = true;
    try {
      const { data: { subscription } } = getBrowserClient().auth.onAuthStateChange((_event, value) => {
        if (alive) { setSession(value); setReady(true); }
      });
      return () => { alive = false; subscription.unsubscribe(); };
    } catch {
      setConfigError('No se pudo iniciar Supabase. Revisá las variables públicas de Herramientas.');
      setReady(true);
    }
  }, []);
  async function login(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (authLock.current) return;
    authLock.current = true; setAuthBusy(true); setAuthError('');
    try {
      const { error } = await getBrowserClient().auth.signInWithPassword({ email: email.trim(), password });
      if (error) setAuthError('No pudimos iniciar sesión. Revisá tus credenciales.');
      else setPassword('');
    } catch { setAuthError('No pudimos conectar con Supabase.'); }
    finally { authLock.current = false; setAuthBusy(false); }
  }
  async function logout() {
    if (authLock.current) return;
    authLock.current = true; setAuthBusy(true); setAuthError('');
    try {
      const { error } = await getBrowserClient().auth.signOut({ scope: 'local' });
      if (error) throw error;
      setSession(null); setPassword('');
    } catch { setAuthError('No pudimos cerrar la sesión. Reintentá.'); }
    finally { authLock.current = false; setAuthBusy(false); }
  }
  return <div className="shell">
    <header className="top"><div className="top-inner"><Brand />{session && <button className="secondary compact" onClick={logout} disabled={authBusy}>Cerrar sesión</button>}</div></header>
    {!ready ? <main className="center" role="status">Iniciando administración…</main> : configError ? <main className="center"><p className="error" role="alert">{configError}</p></main> : !session ? <main className="center"><section className={`card login ${styles.login}`}>
      <span className="eyebrow">ACCESO EXCLUSIVO · CUANTOES</span><h2>Administración comercial</h2><p className="muted">Ingresá con tu cuenta de administrador.</p>
      <form onSubmit={login}><label htmlFor="admin-email">Correo electrónico</label><input id="admin-email" type="email" autoComplete="username" required value={email} onChange={e => setEmail(e.target.value)} />
      <label htmlFor="admin-password">Contraseña</label><input id="admin-password" type="password" autoComplete="current-password" required value={password} onChange={e => setPassword(e.target.value)} />
      {authError && <p className="error" role="alert">{authError}</p>}<button className="primary full" disabled={authBusy}>{authBusy ? 'Ingresando…' : 'Iniciar sesión'}</button></form>
    </section></main> : <><AdminPanel key={session.user.id} email={session.user.email ?? ''} />{authError && <p className="error" role="alert">{authError}</p>}</>}
    <footer>CuantoEs.com.py · Paraguay · Administración privada</footer>
  </div>;
}

function AdminPanel({ email }: { email: string }) {
  const [access, setAccess] = useState<'loading' | 'allowed' | 'denied' | 'error'>('loading');
  const [accessVersion, setAccessVersion] = useState(0);
  const [period, setPeriod] = useState('2027-02');
  const [rows, setRows] = useState<Row[] | null>(null);
  const [listVersion, setListVersion] = useState(0);
  const [listError, setListError] = useState('');
  const [filter, setFilter] = useState('all');
  const [search, setSearch] = useState('');
  const [panel, setPanel] = useState<Panel | null>(null);
  const [notice, setNotice] = useState('');
  const [actionError, setActionError] = useState('');
  const [busy, setBusy] = useState(false);
  const lock = useRef(false);
  const [name, setName] = useState('');
  const [owner, setOwner] = useState('');
  const requestId = useRef<string | null>(null);
  const [first, setFirst] = useState('2027-02');
  const [last, setLast] = useState('2027-11');
  const [note, setNote] = useState('');
  const [history, setHistory] = useState<History[] | null>(null);
  const [historyError, setHistoryError] = useState('');
  useEffect(() => {
    let live = true;
    async function check() {
      try {
        const { data, error } = await getBrowserClient().rpc('cuantoes_escolar_admin_access');
        if (live) setAccess(error ? 'error' : data === true ? 'allowed' : 'denied');
      } catch { if (live) setAccess('error'); }
    }
    void check(); return () => { live = false; };
  }, [accessVersion]);
  useEffect(() => {
    if (access !== 'allowed') return;
    let live = true;
    async function load() {
      try {
        const { data, error } = await getBrowserClient().rpc('cuantoes_escolar_admin_list', { p_period: `${period}-01` });
        if (!live) return;
        if (error) {
          if (error.code === '42501') { setAccess('denied'); setRows(null); setPanel(null); return; }
          throw error;
        }
        setRows((data ?? []) as Row[]);
      } catch (e) { if (live) { setRows(null); setListError(errorText(e)); } }
    }
    void load(); return () => { live = false; };
  }, [access, period, listVersion]);
  useEffect(() => {
    if (access !== 'allowed' || panel?.action !== 'history') return;
    let live = true;
    const chosen = panel;
    async function load() {
      try {
        const { data, error } = await getBrowserClient().rpc('cuantoes_escolar_admin_subscription_history', { p_business_id: chosen.row.business_id, p_period: `${chosen.period}-01` });
        if (!live) return;
        if (error) {
          if (error.code === '42501') { setAccess('denied'); setRows(null); setPanel(null); return; }
          throw error;
        }
        setHistory((data ?? []) as History[]);
      } catch (e) { if (live) setHistoryError(errorText(e)); }
    }
    void load(); return () => { live = false; };
  }, [access, panel]);
  function refresh() { setRows(null); setListError(''); setListVersion(v => v + 1); }
  function checkAgain() { setRows(null); setPanel(null); setListError(''); setNotice(''); setAccess('loading'); setAccessVersion(v => v + 1); }
  function open(action: Action, row?: Row) {
    if (lock.current) return;
    setActionError(''); setNotice(''); setNote(''); setHistory(null); setHistoryError('');
    if (action === 'create') { setPanel({ action }); return; }
    if (!row) return;
    if (action === 'schedule') { setFirst(period); setLast(period <= '2027-11' ? '2027-11' : period); }
    setPanel({ action, row, period });
  }
  function close() { if (!lock.current) { setPanel(null); setActionError(''); } }
  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (!panel || panel.action === 'history' || access !== 'allowed' || lock.current) return;
    lock.current = true; setBusy(true); setActionError(''); setNotice('');
    const chosen = panel;
    try {
      const sb = getBrowserClient();
      if (chosen.action === 'create') {
        if (!uuid.test(owner.trim()) || !name.trim() || name.trim().length > 120) throw { code: '22023', message: 'Ingresá un UID válido y el nombre del transporte.' };
        requestId.current ??= window.crypto.randomUUID();
        const { error } = await sb.rpc('cuantoes_escolar_admin_create_business', { p_owner_id: owner.trim(), p_name: name.trim(), p_request_id: requestId.current });
        if (error) throw error;
        requestId.current = null; setName(''); setOwner('');
        setNotice('Transporte creado correctamente. Ya puede ingresar con su cuenta.');
      } else if (chosen.action === 'schedule') {
        if (!months.includes(first) || !months.includes(last) || first > last) throw { code: '22023', message: 'Elegí un rango mensual válido.' };
        const { data, error } = await sb.rpc('cuantoes_escolar_admin_schedule', { p_business_id: chosen.row.business_id, p_first: `${first}-01`, p_last: `${last}-01` });
        if (error) throw error;
        setNotice(data === 0 ? 'Las suscripciones de ese rango ya estaban generadas.' : `Se generaron ${data} suscripciones de ${money(40000)}. No se duplicaron las existentes.`);
      } else {
        const paid = chosen.action === 'paid';
        if (!paid && note.trim().length < 3) throw { code: '22023', message: 'Indicá el motivo de la reversión.' };
        const { data, error } = await sb.rpc('cuantoes_escolar_admin_set_paid', { p_business_id: chosen.row.business_id, p_period: `${chosen.period}-01`, p_paid: paid, p_note: note.trim() || null });
        if (error) throw error;
        setNotice(data === false ? 'La suscripción ya tenía el estado solicitado.' : paid ? 'Pago de suscripción confirmado.' : 'Confirmación revertida. La suscripción vuelve a estar pendiente.');
      }
      setPanel(null); refresh();
    } catch (e) {
      if ((e as { code?: string })?.code === '42501') { setAccess('denied'); setRows(null); setPanel(null); }
      else setActionError(errorText(e));
    } finally { lock.current = false; setBusy(false); }
  }
  if (access !== 'allowed') return <main className="dashboard"><section className="card">
    <span className="eyebrow">ADMINISTRACIÓN PRIVADA</span><h1>{access === 'loading' ? 'Verificando acceso…' : access === 'denied' ? 'Acceso no autorizado' : 'No pudimos verificar el acceso'}</h1>
    {access !== 'loading' && <><p className="muted">{access === 'denied' ? 'Tu cuenta no está habilitada como administradora de CuantoEs.' : 'Revisá la conexión y la migración de administración.'}</p><button className="secondary" onClick={checkAgain}>Volver a verificar</button></>}
    <p className="note"><a href="/escolar">Volver a CuantoEs Escolar</a></p>
  </section></main>;
  const all = rows ?? [];
  const totalPaid = all.filter(r => r.subscription_status === 'paid').reduce((sum, r) => sum + Number(r.subscription_amount ?? 0), 0);
  const totalPending = all.filter(r => r.subscription_status === 'pending').reduce((sum, r) => sum + Number(r.subscription_amount ?? 0), 0);
  const searchTerm = search.trim().toLocaleLowerCase('es-PY');
  const visible = all.filter(r => (filter === 'all' || filter === r.subscription_status) && (!searchTerm || `${r.business_name} ${(r.owner_emails ?? []).join(' ')}`.toLocaleLowerCase('es-PY').includes(searchTerm)));
  const countRange = months.indexOf(last) - months.indexOf(first) + 1;
  return <main className={`dashboard ${styles.admin}`}>
    <div className="title-row"><div><span className="eyebrow">CUANTOES HERRAMIENTAS · ADMINISTRACIÓN</span><h1>Mis transportistas</h1><p className="muted">Control comercial de CuantoEs Escolar · 2027</p><p className={`note ${styles.account}`}>{email}</p></div><div className="period"><label htmlFor="admin-period">Período comercial</label><MonthSelect id="admin-period" value={period} onChange={v => { setPeriod(v); setPanel(null); setNotice(''); refresh(); }} disabled={busy} /></div></div>
    <div className={styles.toolbar}><button className="primary" onClick={() => open('create')} disabled={busy}>+ Nuevo transporte</button><button className="secondary" onClick={() => { setPanel(null); refresh(); }} disabled={busy}>Actualizar</button><a className={styles.link} href="/escolar">Ir a Escolar</a></div>
    {notice && <p className="success-message" role="status">{notice}</p>}
    {rows && <><section className="hero"><span className="hero-label">Suscripciones pagadas · {labelMonth(period)}</span><div className="hero-amount">{money(totalPaid)}</div><small>{all.filter(r => r.subscription_status === 'paid').length} suscripciones confirmadas · Precio mensual 2027: {money(40000)}</small></section>
      <div className="stats"><div className="card stat"><span>Pendiente de cobro</span><strong className="pending">{money(totalPending)}</strong></div><div className="card stat"><span>Transportes registrados</span><strong>{all.length}</strong></div><div className="card stat"><span>Sin suscripción generada</span><strong>{all.filter(r => r.subscription_status === 'not_scheduled').length}</strong></div></div></>}
    {panel && <section className={`card ${styles.actionCard}`} aria-label="Operación administrativa"><div className="section-heading"><div><span className="eyebrow">OPERACIÓN COMERCIAL</span><h2>{panel.action === 'create' ? 'Nuevo transporte' : panel.action === 'schedule' ? 'Generar suscripciones' : panel.action === 'paid' ? 'Confirmar pago' : panel.action === 'reopen' ? 'Revertir confirmación' : 'Historial de suscripción'}</h2>{panel.action !== 'create' && <p className="muted">{panel.row.business_name} · {labelMonth(panel.period)}</p>}</div><button className="secondary compact" onClick={close} disabled={busy}>Cerrar</button></div>
      {panel.action === 'history' ? <>{historyError && <p className="error" role="alert">{historyError}</p>}{!history && !historyError && <p role="status">Consultando historial…</p>}{history?.length === 0 && <p className="muted">Sin movimientos para este mes.</p>}{history?.map((h, i) => <div key={`${h.created_at}-${i}`} className={styles.history}><strong>{eventText[h.action] ?? h.action}</strong><small className="muted">{dateTime(h.created_at)}</small>{h.note && <p>{h.note}</p>}</div>)}</> : <form onSubmit={submit}><fieldset disabled={busy} className={styles.fieldset}>
        {panel.action === 'create' ? <><p className="muted">Primero creá y confirmá el usuario del propietario en Supabase Authentication. Copiá su UID; no ingreses su contraseña aquí.</p><label htmlFor="business-name">Nombre del transporte</label><input id="business-name" value={name} onChange={e => { setName(e.target.value); requestId.current = null; }} required maxLength={120} placeholder="Transporte Escolar…" /><label htmlFor="owner-id">UID del propietario (Supabase)</label><input id="owner-id" value={owner} onChange={e => { setOwner(e.target.value); requestId.current = null; }} required maxLength={36} placeholder="xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx" autoComplete="off" /><p className="note">El alta no genera cargos automáticamente. Si un intento falla, reintentá con los mismos datos para conservar el identificador.</p></> : panel.action === 'schedule' ? <><div className="form-grid"><div><label htmlFor="first-month">Primer mes</label><MonthSelect id="first-month" value={first} onChange={setFirst} disabled={busy} /></div><div><label htmlFor="last-month">Último mes</label><MonthSelect id="last-month" value={last} onChange={setLast} disabled={busy} /></div></div><div className="installment-preview"><strong>{countRange > 0 ? `${countRange} mes(es) · ${money(40000 * countRange)}` : 'Rango inválido'}</strong><span>Gs. 40.000 por mes. Los meses existentes no se modifican ni se duplican.</span></div></> : <><div className="installment-preview"><strong>{money(Number(panel.row.subscription_amount ?? 0))}</strong><span>{panel.action === 'paid' ? 'Confirmá únicamente si recibiste el pago de CuantoEs.' : 'La suscripción volverá a pendiente. El historial se conservará.'}</span></div><label htmlFor="admin-note">{panel.action === 'reopen' ? 'Motivo de la reversión (obligatorio)' : 'Observación (opcional)'}</label><textarea id="admin-note" rows={3} maxLength={500} value={note} onChange={e => setNote(e.target.value)} required={panel.action === 'reopen'} minLength={panel.action === 'reopen' ? 3 : undefined} /></>}
        {actionError && <p className="error" role="alert">{actionError}</p>}
        <div className="form-actions"><button type="button" className="secondary" onClick={close}>Cancelar</button><button type="submit" className={panel.action === 'reopen' ? 'danger-button' : 'primary'} disabled={busy || (panel.action === 'schedule' && countRange < 1)}>{busy ? 'Guardando…' : panel.action === 'create' ? 'Crear transporte' : panel.action === 'schedule' ? 'Generar suscripciones' : panel.action === 'paid' ? 'Confirmar pago' : 'Revertir pago'}</button></div>
      </fieldset></form>}
    </section>}
    <section className="card"><div className="section-heading"><div><h2>Transportes registrados</h2><p className="muted">{rows ? `${all.length} transporte(s) · ${labelMonth(period)}` : labelMonth(period)}</p></div></div>
      <div className="form-grid"><div><label htmlFor="admin-search">Buscar transporte o correo</label><input id="admin-search" value={search} onChange={e => setSearch(e.target.value)} placeholder="Nombre o correo" /></div><div><label htmlFor="admin-filter">Estado de suscripción</label><select id="admin-filter" value={filter} onChange={e => setFilter(e.target.value)}><option value="all">Todos</option><option value="not_scheduled">Sin generar</option><option value="pending">Pendiente</option><option value="paid">Pagada</option></select></div></div>
      {listError && <p className="error" role="alert">{listError}</p>}{!rows && !listError && <p role="status" className="note">Consultando transportes…</p>}{rows && !visible.length && <p className="note">No hay transportes que coincidan con la búsqueda.</p>}
      {visible.map(r => <article className={styles.business} key={r.business_id}><div className={styles.businessTop}><div><h3>{r.business_name}</h3><p className="muted">{(r.owner_emails ?? []).join(', ') || 'Sin correo de propietario'}</p><small className="muted">{r.active_students} alumno(s) activo(s)</small></div><div className={styles.subscription}><span className={`payment-badge ${r.subscription_status === 'paid' ? 'paid' : r.subscription_status === 'pending' ? 'partial' : ''}`}>{statusText[r.subscription_status]}</span><strong>{r.subscription_amount === null ? '—' : money(Number(r.subscription_amount))}</strong>{r.subscription_paid_at && <small className="muted">Confirmado: {dateTime(r.subscription_paid_at)}</small>}</div></div>
        <div className={styles.toolbar}><button className="secondary compact" onClick={() => open('schedule', r)} disabled={busy}>Generar meses</button>{r.subscription_status === 'pending' && <button className="primary compact" onClick={() => open('paid', r)} disabled={busy}>Marcar pagada</button>}{r.subscription_status === 'paid' && <button className="secondary compact void-link" onClick={() => open('reopen', r)} disabled={busy}>Revertir pago</button>}<button className="secondary compact" onClick={() => open('history', r)} disabled={busy}>Historial</button></div></article>)}
    </section>
    <p className="note">Los importes corresponden a suscripciones del período seleccionado, no al efectivo recibido durante ese mes. Los meses sin generar no se consideran deudas. No se suspende el servicio automáticamente ni se modifican los cobros a las familias.</p>
  </main>;
}
