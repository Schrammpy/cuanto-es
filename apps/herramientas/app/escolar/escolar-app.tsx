'use client';

import { useEffect, useRef, useState, type FormEvent } from 'react';
import type { Session } from '@supabase/supabase-js';
import { getBrowserClient } from '@/lib/supabase';
import StudentManager from './student-manager';
import PaymentManager from './payment-manager';
import MonthlyReportPanel from './monthly-report-panel';
import ParentManager from './parent-manager';
import BusinessProfileManager from './business-profile-manager';
import type { BusinessProfile } from './business-profile';
import profileStyles from './business-profile.module.css';
import type { PaymentTarget, PaymentFocus, ParentFocus } from './school-navigation';
type Scoped<T> = T & { scope: string };

type Business = {
  business_id: string; business_name: string; member_role: 'owner' | 'operator';
  active_students: number; period_installments: number;
  expected_amount: number; applied_amount: number; pending_amount: number;
};
type Dashboard = { userId: string; period: string; businesses: Business[]; error: string };
const money = (n: number) => `Gs. ${new Intl.NumberFormat('es-PY', { maximumFractionDigits: 0 }).format(n)}`;
function defaultPeriod() {
  const parts = new Intl.DateTimeFormat('en-CA', { timeZone: 'America/Asuncion', year: 'numeric', month: '2-digit' }).formatToParts(new Date());
  const y = parts.find(p => p.type === 'year')?.value ?? '2027';
  const m = parts.find(p => p.type === 'month')?.value ?? '02';
  return `${y}-${m}` < '2027-02' ? '2027-02' : `${y}-${m}`;
}
const periodLabel = (p: string) => new Intl.DateTimeFormat('es-PY', { month: 'long', year: 'numeric', timeZone: 'UTC' }).format(new Date(`${p}-01T12:00:00Z`));
function Brand() { return <div className="brand" aria-label="CuantoEs Escolar"><span className="brand-icon">Gs.</span><span>Cuanto<strong>Es</strong><small>Escolar</small></span></div>; }

export default function EscolarApp() {
  const [session, setSession] = useState<Session | null>(null);
  const [ready, setReady] = useState(false);
  const [configError, setConfigError] = useState('');
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [authError, setAuthError] = useState('');
  const [busy, setBusy] = useState(false);
  const [period, setPeriod] = useState('2027-02');
  const [result, setResult] = useState<Dashboard | null>(null);
  const [businessId, setBusinessId] = useState('');
  const [reload, setReload] = useState(0);
  const [tab, setTab] = useState<'dashboard' | 'students' | 'payments' | 'parents' | 'settings'>('dashboard');
  const userId = session?.user.id;
  const navigationId = useRef(0);
  const [paymentFocus, setPaymentFocus] = useState<Scoped<PaymentFocus> | null>(null);
  const [parentFocus, setParentFocus] = useState<Scoped<ParentFocus> | null>(null);
  const [paymentLock, setPaymentLock] = useState<string | null>(null);
  const [navigationNotice, setNavigationNotice] = useState('');
  const [profileLock, setProfileLock] = useState<string | null>(null);

  useEffect(() => {
    let alive = true;
    setPeriod(defaultPeriod());
    try {
      const sb = getBrowserClient();
      const { data: { subscription } } = sb.auth.onAuthStateChange((_event, current) => {
        if (alive) { setSession(current); setReady(true); }
      });
      return () => { alive = false; subscription.unsubscribe(); };
    } catch {
      setConfigError('No se pudo iniciar Supabase. Revisá las dos variables públicas en apps/herramientas/.env.local y reiniciá el servidor.');
      setReady(true);
    }
  }, []);

  useEffect(() => {
    if (!userId || !/^\d{4}-(0[1-9]|1[0-2])$/.test(period)) return;
    let alive = true;
    async function load() {
      try {
        const { data, error } = await getBrowserClient().rpc('cuantoes_escolar_dashboard', { p_period: `${period}-01` });
        if (!alive || !userId) return;
        setResult({ userId, period, businesses: error ? [] : ((data ?? []) as Business[]), error: error ? `No pudimos consultar el panel (${error.code || 'API'}). Verificá la migración y reintentá.` : '' });
      } catch {
        if (alive && userId) setResult({ userId, period, businesses: [], error: 'No se pudo conectar con Supabase. Revisá tu conexión y reintentá.' });
      }
    }
    void load();
    return () => { alive = false; };
  }, [userId, period, reload]);

  async function login(e: FormEvent<HTMLFormElement>) {
    e.preventDefault(); setAuthError(''); setBusy(true);
    try {
      const { error } = await getBrowserClient().auth.signInWithPassword({ email: email.trim(), password });
      if (error) setAuthError('No pudimos iniciar sesión. Revisá tus datos o contactá con CuantoEs.');
      else setPassword('');
    } catch { setAuthError('No se pudo conectar. Volvé a intentar.'); }
    finally { setBusy(false); }
  }
  async function logout() {
    setBusy(true); setAuthError('');
    try {
      const { error } = await getBrowserClient().auth.signOut({ scope: 'local' });
      if (error) setAuthError('No se pudo cerrar la sesión. Volvé a intentar.');
      else { setSession(null); setResult(null); setBusinessId(''); setPassword(''); setTab('dashboard'); setPaymentFocus(null); setParentFocus(null); setNavigationNotice(''); setProfileLock(null); }
    } catch { setAuthError('No se pudo cerrar la sesión. Volvé a intentar.'); }
    finally { setBusy(false); }
  }
  const current = result?.userId === userId && result?.period === period ? result : null;
  const businesses = current?.businesses ?? [];
  const business = businesses.find(b => b.business_id === businessId) ?? businesses[0];
  const refresh = () => { setResult(null); setReload(x => x + 1); };
  const scope = `${userId}:${business?.business_id ?? ''}`;
  const profileBusy = profileLock === scope;
  function profileSaved(profile: BusinessProfile) {
    if (!business || !userId) return;
    setResult(previous => previous?.userId === userId ? { ...previous, businesses: previous.businesses.map(b => b.business_id === business.business_id ? { ...b, business_name: profile.business_name } : b) } : previous);
    setReload(n => n + 1);
  }
  const currentPaymentFocus = paymentFocus?.scope === scope && paymentFocus.period === period ? paymentFocus : null;
  const currentParentFocus = parentFocus?.scope === scope ? parentFocus : null;

  function goToPayments(target: PaymentTarget) {
    if (!business || !userId) return;
    if (paymentLock === scope) {
      setNavigationNotice('Hay un formulario de cobro o anulación abierto. Terminá o cancelá esa operación antes de abrir otra cuota.');
      setTab('payments');
      return;
    }
    setNavigationNotice('');
    setPaymentFocus({ ...target, scope, id: ++navigationId.current, handled: false });
    setBusinessId(business.business_id);
    if (target.period !== period) { setResult(null); setPeriod(target.period); }
    setTab('payments');
  }
  function goToParents(studentId: string) {
    if (!business || !userId) return;
    setNavigationNotice('');
    setParentFocus({ studentId, scope, id: ++navigationId.current, handled: false });
    setTab('parents');
  }
  function changePeriod(next: string) {
    if (next === period) return;
    if (paymentLock === scope) {
      setNavigationNotice('Terminá o cancelá el formulario de Cobros antes de cambiar el período.');
      setTab('payments');
      return;
    }
    setNavigationNotice(''); setPaymentFocus(null); setResult(null); setPeriod(next);
  }

  return <div className="shell">
    <header className="top"><div className="top-inner"><Brand />{session && <button className="secondary compact" onClick={logout} disabled={busy || profileBusy}>Cerrar sesión</button>}</div></header>
    {!ready ? <main className="center"><p role="status">Iniciando CuantoEs Escolar…</p></main> : configError ? <main className="center"><section className="card login"><h1>Configuración pendiente</h1><p className="error" role="alert">{configError}</p></section></main> : !session ?
      <main className="login-layout">
        <section className="intro"><span className="eyebrow">CUANTOES HERRAMIENTAS</span><h1>Tu transporte. <br/>Tus cobros. <br/><span>Todo al día.</span></h1><p>Administrá las mensualidades de tus alumnos desde tu celular, sin tarjetas de papel.</p><div className="price"><strong>Gs. 40.000</strong><span>por mes · precio fijo durante 2027</span></div></section>
        <section className="card login"><span className="eyebrow">ACCESO DE TRANSPORTISTAS</span><h2>Bienvenido</h2><p className="muted">Ingresá con la cuenta habilitada por CuantoEs.</p><form onSubmit={login}>
          <label htmlFor="email">Correo electrónico</label><input id="email" type="email" autoComplete="username" value={email} onChange={e => setEmail(e.target.value)} placeholder="tu@email.com" required />
          <label htmlFor="password">Contraseña</label><input id="password" type="password" autoComplete="current-password" value={password} onChange={e => setPassword(e.target.value)} required />
          {authError && <p className="error" role="alert">{authError}</p>}
          <button className="primary full" disabled={busy}>{busy ? 'Ingresando…' : 'Iniciar sesión'}</button>
        </form><p className="note"><a href="/escolar/recuperar" style={{color: 'var(--blue-dark)', fontWeight: 700}}>¿Olvidaste tu contraseña?</a></p><p className="note">¿Todavía no tenés una cuenta? Contactá con CuantoEs para activar tu transporte.</p></section>
      </main> :
      <main className="dashboard">
        {authError && <p className="error" role="alert">{authError}</p>}
        <div className="title-row"><div><span className="eyebrow">PANEL DEL TRANSPORTISTA</span><h1>{business?.business_name ?? 'Mi transporte'}</h1><p className="muted">{tab === 'dashboard' ? 'Resumen de mensualidades' : tab === 'students' ? 'Gestión de alumnos y contratos' : tab === 'parents' ? 'Tarjetas digitales y solicitudes' : tab === 'settings' ? 'Información comercial y datos de pago' : 'Control de mensualidades y pagos'}</p></div>{(tab === 'dashboard' || tab === 'payments') && <div className="period"><label htmlFor="period">Período</label><input id="period" type="month" min="2026-01" max="2099-12" value={period} onChange={e => { if (e.target.validity.valid && e.target.value) { changePeriod(e.target.value); } }} /></div>}</div>
        {!current ? <section className="card" role="status">Consultando tu transporte…</section> : current.error ? <section className="card"><p className="error" role="alert">{current.error}</p><button className="secondary" onClick={refresh}>Reintentar</button></section> : !business ? <section className="card"><h2>Cuenta sin transporte asignado</h2><p>Tu sesión está activa, pero CuantoEs todavía no habilitó un negocio para esta cuenta.</p><button className="secondary" onClick={refresh}>Volver a consultar</button></section> : <>
          {businesses.length > 1 && <div className="business-select"><label htmlFor="business">Elegí tu transporte</label><select id="business" disabled={profileBusy} value={business.business_id} onChange={e => { setBusinessId(e.target.value); setPaymentFocus(null); setParentFocus(null); setNavigationNotice(''); }}>{businesses.map(b => <option key={b.business_id} value={b.business_id}>{b.business_name}</option>)}</select></div>}
          <nav className={`school-nav ${profileStyles.nav}`} aria-label="Secciones de CuantoEs Escolar"><button type="button" className={tab === 'dashboard' ? 'selected' : ''} aria-pressed={tab === 'dashboard'} disabled={profileBusy} onClick={() => setTab('dashboard')}>Inicio</button><button type="button" className={tab === 'students' ? 'selected' : ''} aria-pressed={tab === 'students'} disabled={profileBusy} onClick={() => setTab('students')}>Mis alumnos</button><button type="button" className={tab === 'payments' ? 'selected' : ''} aria-pressed={tab === 'payments'} disabled={profileBusy} onClick={() => setTab('payments')}>Cobros</button><button type="button" className={tab === 'parents' ? 'selected' : ''} aria-pressed={tab === 'parents'} disabled={profileBusy} onClick={() => setTab('parents')}>Padres</button><button type="button" className={tab === 'settings' ? 'selected' : ''} aria-pressed={tab === 'settings'} disabled={profileBusy} onClick={() => setTab('settings')}>Configuración</button></nav>
          {navigationNotice && tab === 'payments' && <p className="note" role="status">{navigationNotice} <button type="button" className="secondary compact" onClick={()=>setNavigationNotice('')}>Cerrar aviso</button></p>}
          {(tab === 'dashboard' || tab === 'payments') && <MonthlyReportPanel key={scope} businessId={business.business_id} userId={session.user.id} disabled={busy || profileBusy || paymentLock === scope} />}
          <div hidden={tab !== 'dashboard'}>
          <section className="hero"><div className="hero-label">Aplicado a cuotas de {periodLabel(period)}</div><div className="hero-amount">{money(business.applied_amount)}</div><div className="progress" role="progressbar" aria-label="Porcentaje de cuotas cubiertas" aria-valuemin={0} aria-valuemax={100} aria-valuenow={business.expected_amount ? Math.max(0, Math.min(100, Math.round((business.expected_amount-business.pending_amount)/business.expected_amount*100))) : 0}><div style={{width: `${business.expected_amount ? Math.max(0, Math.min(100, (business.expected_amount-business.pending_amount)/business.expected_amount*100)) : 0}%`}} /></div><small>Importe de las cuotas del período: {money(business.expected_amount)}</small></section>
          <div className="stats"><section className="card stat"><span>Pendiente del mes</span><strong className="pending">{money(business.pending_amount)}</strong></section><section className="card stat"><span>Alumnos activos</span><strong>{business.active_students}</strong></section><section className="card stat"><span>Cuotas del período</span><strong>{business.period_installments}</strong></section></div>
          {business.applied_amount + business.pending_amount > business.expected_amount && <p className="error" role="alert">Hay aplicaciones por encima del importe previsto. Revisar con CuantoEs.</p>}
          <section className="card setup"><div><span className="eyebrow">MIS ALUMNOS</span><h2>{business.active_students === 0 ? 'Tu transporte está listo' : 'Administrá tus alumnos'}</h2><p className="muted">{business.active_students === 0 ? 'Registrá tu primer alumno y generá sus cuotas automáticamente.' : 'Consultá tus alumnos y agregá nuevas fichas de transporte.'}</p></div><div className="setup-actions"><button className="primary" onClick={() => setTab('students')}>Ir a mis alumnos</button><button className="secondary" onClick={() => setReload(x => x + 1)}>Actualizar</button></div></section>
          <section className="card setup payment-setup"><div><span className="eyebrow">COBROS</span><h2>Registrá tus pagos</h2><p className="muted">Consultá las cuotas, los saldos y el historial de este mes.</p></div><button className="primary" onClick={() => setTab('payments')}>Ir a cobros</button></section>
          <section className="card setup payment-setup"><div><span className="eyebrow">PADRES Y TUTORES</span><h2>Compartí tarjetas digitales</h2><p className="muted">Invitá a las familias y revisá sus solicitudes.</p></div><button className="primary" onClick={() => setTab('parents')}>Ir a padres</button></section>
          <p className="note">El resumen muestra pagos aplicados a las cuotas del período seleccionado, no necesariamente dinero recibido en ese mes. Los pagos anulados no se incluyen.</p>
          </div>
          {tab === 'settings' && <BusinessProfileManager key={scope} businessId={business.business_id} isOwner={business.member_role === 'owner'} onSaved={profileSaved} onBusyChange={locked => setProfileLock(previous => locked ? scope : previous === scope ? null : previous)} />}
          <div hidden={tab !== 'students'}><StudentManager key={`${userId}:${business.business_id}`} businessId={business.business_id} period={period} active={tab === 'students'} isOwner={business.member_role === 'owner'} onCreated={() => setReload(x => x + 1)} onGoToPayments={goToPayments} onGoToParents={goToParents} /></div>
          <div hidden={tab !== 'parents'}><ParentManager key={`${userId}:${business.business_id}`} businessId={business.business_id} active={tab === 'parents'} onGoToPayments={goToPayments} focus={currentParentFocus} onFocusHandled={id=>setParentFocus(f=>f?.id===id?{...f,handled:true}:f)} /></div>
          <div hidden={tab !== 'payments'}><PaymentManager key={`${userId}:${business.business_id}:${period}`} userId={session.user.id} businessId={business.business_id} businessName={business.business_name} period={period} isOwner={business.member_role === 'owner'} active={tab === 'payments'} onChanged={() => setReload(x => x + 1)} focus={currentPaymentFocus} onFocusHandled={id=>setPaymentFocus(f=>f?.id===id?{...f,handled:true}:f)} onClearFocus={id=>setPaymentFocus(f=>f?.id===id?null:f)} onNavigationLock={setPaymentLock} /></div>
        </>}
      </main>}
    <footer><span>CuantoEs.com.py · Paraguay</span><span>CuantoEs Escolar · 2027</span></footer>
  </div>;
}
