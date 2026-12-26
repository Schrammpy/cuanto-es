'use client';

import { useEffect, useRef, useState, type FormEvent } from 'react';
import { getBrowserClient } from '@/lib/supabase';
import type { PaymentFocus } from './school-navigation';
import { confirmationDraft, reminderDraft, whatsappPhone } from './whatsapp-message';

type Method = 'cash' | 'transfer' | 'qr' | 'other';
type Installment = {
  installment_id: string; student_id: string; student_name: string;
  customer_name: string; customer_whatsapp: string; period: string; due_on: string;
  expected_amount: number; applied_amount: number; pending_amount: number;
  payment_status: 'paid' | 'partial' | 'overdue' | 'pending';
};
type Payment = {
  payment_id: string; installment_id: string; student_name: string; period: string;
  amount: number; applied_amount: number; method: string; received_at: string;
  voided_at: string | null; void_reason: string | null;
};
type Attempt = { installmentId: string; period: string; amount: number; method: Method; requestId: string };
type MessageTarget = { kind: 'reminder'; installmentId: string } | { kind: 'confirmation'; installmentId: string; paymentId: string };
type Props = { businessId: string; businessName: string; userId: string; period: string; isOwner: boolean; active: boolean; onChanged: () => void;
  focus: PaymentFocus | null; onFocusHandled: (id: number) => void; onClearFocus: (id: number) => void;
  onNavigationLock: (scope: string | null) => void;
};
const methods: Record<Method, string> = { cash: 'Efectivo', transfer: 'Transferencia', qr: 'QR', other: 'Otro' };
const statuses: Record<Installment['payment_status'], string> = { paid: 'Pagado', partial: 'Pago parcial', overdue: 'Vencido', pending: 'Pendiente' };
const money = (n: number) => `Gs. ${new Intl.NumberFormat('es-PY', { maximumFractionDigits: 0 }).format(n)}`;
const normal = (s: string) => s.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase();
const monthLabel = (p: string) => new Intl.DateTimeFormat('es-PY', { month: 'long', year: 'numeric', timeZone: 'UTC' }).format(new Date(`${p.slice(0,7)}-01T12:00:00Z`));
const dateLabel = (p: string) => new Intl.DateTimeFormat('es-PY', { day:'2-digit', month:'2-digit', year:'numeric', timeZone:'UTC' }).format(new Date(`${p.slice(0,10)}T12:00:00Z`));
const timeLabel = (p: string) => new Intl.DateTimeFormat('es-PY', { dateStyle:'short', timeStyle:'short', timeZone:'America/Asuncion' }).format(new Date(p));
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
function validAttempt(a: unknown): a is Attempt {
  if (!a || typeof a !== 'object') return false;
  const x = a as Attempt;
  return typeof x.installmentId === 'string' && uuid.test(x.installmentId) && typeof x.requestId === 'string' && uuid.test(x.requestId)
    && typeof x.period === 'string' && /^\d{4}-(0[1-9]|1[0-2])$/.test(x.period)
    && Number.isSafeInteger(x.amount) && x.amount > 0 && Object.prototype.hasOwnProperty.call(methods, x.method);
}
function methodLabel(method: string) { return Object.prototype.hasOwnProperty.call(methods, method) ? methods[method as Method] : 'Otro'; }

export default function PaymentManager({ businessId, businessName, userId, period, isOwner, active: visibleTab, onChanged, focus, onFocusHandled, onClearFocus, onNavigationLock }: Props) {
  const storageKey = `cuantoes-escolar-payment-v1:${userId}:${businessId}`;
  const [installments, setInstallments] = useState<Installment[]>([]);
  const [payments, setPayments] = useState<Payment[]>([]);
  const [loading, setLoading] = useState(true);
  const [listError, setListError] = useState('');
  const [reload, setReload] = useState(0);
  const [search, setSearch] = useState('');
  const [filter, setFilter] = useState<'all' | 'pending' | 'paid'>('all');
  const [selectedId, setSelectedId] = useState<string | null>(null);
  const [amount, setAmount] = useState('');
  const [method, setMethod] = useState<Method>('cash');
  const [attempt, setAttempt] = useState<Attempt | null>(null);
  const [storageReady, setStorageReady] = useState(false);
  const [storageError, setStorageError] = useState('');
  const [saving, setSaving] = useState(false);
  const [formError, setFormError] = useState('');
  const [notice, setNotice] = useState('');
  const [messageTarget, setMessageTarget] = useState<MessageTarget | null>(null);
  const [lastConfirmed, setLastConfirmed] = useState<{paymentId: string; installmentId: string} | null>(null);
  const messageRef = useRef<HTMLElement>(null);
  const [voidId, setVoidId] = useState<string | null>(null);
  const [reason, setReason] = useState('');
  const [voidUncertain, setVoidUncertain] = useState(false);
  const inFlight = useRef(false);
  const alive = useRef(true);
  const formRef = useRef<HTMLElement>(null);
  const focusId = focus?.id ?? null;
  const [loadedFocusId, setLoadedFocusId] = useState<number | null>(null);
  const [navigationNotice, setNavigationNotice] = useState('');
  const handledFocus = useRef<number | null>(null);
  // Do not let a shortcut replace an unfinished form or a non-persisted void.
  // A persisted payment attempt may change months; it is recovered by sessionStorage.
  useEffect(() => {
    onNavigationLock(saving || selectedId || voidId ? `${userId}:${businessId}` : null);
    return () => onNavigationLock(null);
  }, [saving, selectedId, voidId, userId, businessId, onNavigationLock]);
  useEffect(() => { alive.current = true; return () => { alive.current = false; }; }, []);

  // Retain the request ID across reloads in the same tab, without storing student names or phone numbers.
  useEffect(() => {
    try {
      const raw = sessionStorage.getItem(storageKey);
      if (raw) {
        const parsed: unknown = JSON.parse(raw);
        if (!validAttempt(parsed)) throw new Error('invalid pending request');
        setAttempt(parsed);
      }
      setStorageReady(true);
    } catch { setStorageError('No pudimos recuperar el control de reintentos de este navegador. Revisá el historial antes de registrar otro pago y contactá con CuantoEs.'); }
  }, [storageKey]);

  useEffect(() => {
    if (!visibleTab) return;
    let active = true;
    async function load() {
      setLoading(true); setListError(''); setLoadedFocusId(null); setMessageTarget(null);
      try {
        const sb = getBrowserClient();
        const args = { p_business_id: businessId, p_period: `${period}-01` };
        const [i, p] = await Promise.all([
          sb.rpc('cuantoes_escolar_list_installments', args),
          sb.rpc('cuantoes_escolar_list_payments', args),
        ]);
        if (!active) return;
        if (i.error || p.error) { setInstallments([]); setPayments([]); setListError(`No pudimos consultar los cobros (${i.error?.code || p.error?.code || 'API'}).`); }
        else {
          setInstallments(((i.data ?? []) as Installment[]).map(x => ({ ...x, expected_amount: Number(x.expected_amount), applied_amount: Number(x.applied_amount), pending_amount: Number(x.pending_amount) })));
          setPayments(((p.data ?? []) as Payment[]).map(x => ({ ...x, amount: Number(x.amount), applied_amount: Number(x.applied_amount) })));
          setLoadedFocusId(focusId);
        }
      } catch { if (active) { setInstallments([]); setPayments([]); setListError('No pudimos conectar con Supabase. Volvé a intentar.'); } }
      finally { if (active) setLoading(false); }
    }
    void load();
    return () => { active = false; };
  }, [businessId, period, reload, visibleTab, focusId]);

  useEffect(() => {
    if (!saving && !attempt && !voidUncertain) return;
    const warn = (event: BeforeUnloadEvent) => { event.preventDefault(); event.returnValue = ''; };
    window.addEventListener('beforeunload', warn);
    return () => window.removeEventListener('beforeunload', warn);
  }, [saving, attempt, voidUncertain]);
  useEffect(() => { if (selectedId || voidId) formRef.current?.scrollIntoView({ block:'nearest', behavior:'smooth' }); }, [selectedId, voidId]);

  // Only a successful, fresh load for this exact shortcut can open a form.
  // Never send a payment here: confirmation remains in the existing form.
  useEffect(() => {
    if (!visibleTab || !focus || focus.handled || handledFocus.current === focus.id || loading || listError || loadedFocusId !== focus.id || (!storageReady && !storageError)) return;
    handledFocus.current = focus.id;
    if (storageError || attempt || saving || voidId || selectedId || inFlight.current) {
      setNavigationNotice('No se abrió la nueva cuota: primero resolvé el formulario o el registro pendiente de confirmación. Después podés volver a la ficha.');
      onClearFocus(focus.id);
      return;
    }
    setSearch(''); setFilter('all'); setNavigationNotice('');
    const item = installments.find(i => i.installment_id === focus.installmentId && i.student_id === focus.studentId && i.period.slice(0, 7) === period);
    if (!item) {
      setNavigationNotice('La cuota seleccionada no está disponible en este listado. Puede estar cancelada o fuera de los registros cargados. No se abrió ningún pago.');
    } else if (focus.autoOpen && item.pending_amount > 0 && Number.isSafeInteger(item.pending_amount)) {
      setSelectedId(item.installment_id); setAmount(String(item.pending_amount)); setMethod('cash'); setFormError(''); setNotice('');
    }
    onFocusHandled(focus.id);
  }, [visibleTab, focus, loading, listError, loadedFocusId, storageReady, storageError, attempt, saving, voidId, selectedId, installments, period, onClearFocus, onFocusHandled]);

  const selected = installments.find(i => i.installment_id === selectedId);
  // A refreshed list may no longer contain a previously selected installment.
  useEffect(() => {
    if (visibleTab && selectedId && !selected && !loading && !listError && !saving && !attempt) {
      setSelectedId(null); setAmount('');
      setNavigationNotice('La cuota ya no está disponible. Consultá el listado actualizado.');
    }
  }, [visibleTab, selectedId, selected, loading, listError, saving, attempt]);
  const voidPayment = payments.find(p => p.payment_id === voidId);
  const refresh = () => { setMessageTarget(null); setLoading(true); setReload(n => n + 1); };
  const locked = saving || !!attempt || !!voidId || !storageReady || (!!focus && !focus.handled);
  const payable = Number(amount);
  const amountOk = !!selected && /^\d+$/.test(amount) && Number.isSafeInteger(payable) && payable > 0 && payable <= selected.pending_amount;
  const query = normal(search.trim());
  // A shortcut is an exact UUID filter, never a name/phone search (homonyms are possible).
  // If recovering an unrelated payment, do not hide its history behind a shortcut.
  const activeFocus = focus?.handled && (!attempt || attempt.installmentId === focus.installmentId) ? focus : null;
  const focusedInstallment = activeFocus ? installments.find(i => i.installment_id === activeFocus.installmentId && i.student_id === activeFocus.studentId) : undefined;
  const visible = activeFocus ? installments.filter(i => i.installment_id === activeFocus.installmentId && i.student_id === activeFocus.studentId) : installments.filter(i => (filter === 'all' || (filter === 'paid' ? i.pending_amount === 0 : i.pending_amount > 0)) && normal(`${i.student_name} ${i.customer_name} ${i.customer_whatsapp}`).includes(query));
  const visiblePayments = activeFocus ? payments.filter(p => p.installment_id === activeFocus.installmentId) : payments;

  // Build the message from the currently authorized, loaded records, never from a pending payment attempt.
  const canPrepareMessage = visibleTab && !loading && !listError && !locked && !selectedId && !storageError;
  const messageContact = messageTarget && canPrepareMessage ? installments.find(i => i.installment_id === messageTarget.installmentId && (!activeFocus || i.installment_id === activeFocus.installmentId)) : undefined;
  const messagePayment = messageTarget?.kind === 'confirmation' ? visiblePayments.find(p => p.payment_id === messageTarget.paymentId && p.installment_id === messageTarget.installmentId) : undefined;
  const draft = messageContact && messageTarget ? (messageTarget.kind === 'reminder' ? reminderDraft(messageContact, businessName) : messagePayment ? confirmationDraft(messageContact, messagePayment, businessName) : null) : null;
  const lastPayment = lastConfirmed ? visiblePayments.find(p => p.payment_id === lastConfirmed.paymentId && p.installment_id === lastConfirmed.installmentId && !p.voided_at) : undefined;
  const lastContact = lastPayment ? installments.find(i => i.installment_id === lastPayment.installment_id) : undefined;
  function prepareMessage(target: MessageTarget) {
    if (!canPrepareMessage) return;
    setMessageTarget(target);
  }
  useEffect(() => { if (messageTarget) messageRef.current?.scrollIntoView({ block:'nearest', behavior:'smooth' }); }, [messageTarget]);
  useEffect(() => { if (!visibleTab) setMessageTarget(null); }, [visibleTab]);

  function openPayment(i: Installment) {
    if (locked || loading || i.pending_amount <= 0 || !Number.isSafeInteger(i.pending_amount)) return;
    setMessageTarget(null); setLastConfirmed(null); setSelectedId(i.installment_id); setAmount(String(i.pending_amount)); setMethod('cash'); setFormError(''); setNotice('');
  }
  function clearAttempt(a: Attempt) {
    try {
      const current = sessionStorage.getItem(storageKey);
      if (current && (JSON.parse(current) as Attempt).requestId === a.requestId) sessionStorage.removeItem(storageKey);
      setAttempt(null);
    } catch { setStorageError('El navegador no pudo limpiar el control de reintentos. No registres otro pago hasta verificar el historial.'); }
  }
  async function sendPayment(a: Attempt, recovering: boolean) {
    if (inFlight.current) return;
    inFlight.current = true; setSaving(true); setFormError(''); setNotice(''); setMessageTarget(null); setLastConfirmed(null);
    try {
      const { data, error } = await getBrowserClient().rpc('cuantoes_escolar_record_payment', {
        p_business_id: businessId, p_installment_id: a.installmentId, p_amount: a.amount, p_method: a.method, p_request_id: a.requestId,
      });
      if (!alive.current) return;
      if (error) {
        if (!recovering && (error.code === '22023' || error.code === '42501')) {
          clearAttempt(a); setFormError(error.code === '42501' ? 'Tu cuenta no tiene permiso para registrar este cobro.' : 'El servidor rechazó el pago. Revisá el saldo y los datos.'); refresh(); onChanged();
        } else {
          setFormError(`No pudimos confirmar el pago (${error.code || 'API'}). Reintentá este mismo registro o verificá el historial antes de registrar otro.`); refresh(); onChanged();
        }
        return;
      }
      if (typeof data !== 'string' || !uuid.test(data)) { setFormError('No recibimos una confirmación válida. Reintentá el mismo pago.'); refresh(); onChanged(); return; }
      clearAttempt(a); setSelectedId(null); setAmount(''); setLastConfirmed({paymentId: data, installmentId: a.installmentId});
      setNotice(`Pago de ${money(a.amount)} registrado correctamente para ${monthLabel(a.period)}.`);
      refresh(); onChanged();
    } catch { if (alive.current) { setFormError('No pudimos confirmar el pago. Conservamos el mismo identificador para que puedas reintentarlo sin duplicarlo.'); refresh(); onChanged(); } }
    finally { inFlight.current = false; if (alive.current) setSaving(false); }
  }
  async function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (locked || storageError || loading || listError || inFlight.current || !selected || !amountOk) return;
    try {
      // Persist before sending. If storage is unavailable, don't start an untracked operation.
      const a: Attempt = { installmentId: selected.installment_id, period, amount: payable, method, requestId: crypto.randomUUID() };
      if (sessionStorage.getItem(storageKey)) { setFormError('Hay un registro pendiente. Recargá la página para recuperarlo antes de continuar.'); return; }
      sessionStorage.setItem(storageKey, JSON.stringify(a)); setAttempt(a);
      await sendPayment(a, false);
    } catch { setStorageError('No pudimos preparar el registro seguro de este pago. No se envió un nuevo pago.'); }
  }
  function releaseAttempt() {
    if (!attempt || saving || !window.confirm('¿Ya verificaste el historial y el saldo de la cuota correspondiente? Si el pago existe, no lo registres otra vez. ¿Cerrar este reintento?')) return;
    clearAttempt(attempt); setSelectedId(null); setFormError(''); refresh(); onChanged();
  }
  function openVoid(p: Payment) {
    if (!isOwner || locked || selectedId || loading || p.voided_at) return;
    setMessageTarget(null); setLastConfirmed(null); setVoidId(p.payment_id); setReason(''); setVoidUncertain(false); setFormError(''); setNotice('');
  }
  async function submitVoid(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!isOwner || !voidId || attempt || inFlight.current || reason.trim().length < 3 || reason.trim().length > 200) return;
    if (!voidUncertain && !window.confirm('¿Confirmás anular este pago? El saldo pendiente volverá a aumentar y el historial se conservará.')) return;
    inFlight.current = true; setSaving(true); setFormError(''); setNotice('');
    try {
      const { data, error } = await getBrowserClient().rpc('cuantoes_escolar_void_payment', { p_business_id: businessId, p_payment_id: voidId, p_reason: reason.trim() });
      if (!alive.current) return;
      if (error || data !== voidId) {
        if (!voidUncertain && (error?.code === '22023' || error?.code === '42501')) setFormError('El servidor rechazó la anulación. Revisá el movimiento y tus permisos.');
        else { setVoidUncertain(true); setFormError('No pudimos confirmar la anulación. Podés reintentar con el mismo motivo o verificar el historial.'); }
        refresh(); onChanged(); return;
      }
      setVoidId(null); setReason(''); setVoidUncertain(false); setNotice('Pago anulado correctamente. El saldo de la cuota fue actualizado.'); refresh(); onChanged();
    } catch { if (alive.current) { setVoidUncertain(true); setFormError('No pudimos confirmar la anulación. Reintentá con el mismo motivo o verificá el historial.'); refresh(); onChanged(); } }
    finally { inFlight.current = false; if (alive.current) setSaving(false); }
  }
  function closeVoid() {
    if (saving || (voidUncertain && !window.confirm('Verificá en el historial si el pago fue anulado antes de continuar. ¿Cerrar este formulario?'))) return;
    setVoidId(null); setReason(''); setVoidUncertain(false); setFormError(''); refresh(); onChanged();
  }

  return <section className="payment-section" aria-label="Gestión de cobros">
    <div className="section-heading"><div><h2>Cobros</h2><p className="muted">Registrá y consultá los pagos de {monthLabel(period)}.</p></div><button className="secondary compact" disabled={loading || saving} onClick={refresh}>Actualizar</button></div>
    {notice && <p className="success-message" role="status">{notice}</p>}
    {notice && canPrepareMessage && lastPayment && lastContact && confirmationDraft(lastContact, lastPayment, businessName) && <section className="card" aria-label="Avisar pago registrado"><div className="section-heading"><div><strong>Avisá a la familia</strong><p className="muted">El pago ya figura en el historial. Podés preparar su confirmación por WhatsApp.</p></div><button type="button" className="secondary compact" onClick={()=>prepareMessage({kind:'confirmation',installmentId:lastPayment.installment_id,paymentId:lastPayment.payment_id})}>Avisar pago por WhatsApp</button></div></section>}
    {navigationNotice && <p className="note" role="status">{navigationNotice}</p>}
    {focus && <section className="card" aria-label="Acceso desde ficha"><div className="section-heading"><div><strong>{focusedInstallment ? `Cuota de ${focusedInstallment.student_name}` : 'Cuota seleccionada'}</strong><p className="muted">{monthLabel(period)} · {focus.handled ? 'Vista de una sola mensualidad y sus movimientos.' : 'Buscando la cuota seleccionada…'}</p></div><button type="button" className="secondary compact" disabled={saving} onClick={()=>{setMessageTarget(null);onClearFocus(focus.id);setNavigationNotice('');setSearch('');setFilter('all');}}>Ver todos los alumnos</button></div></section>}
    {storageError && <p className="error" role="alert">{storageError}</p>}
    {draft && <section className="card payment-form" ref={messageRef} aria-label="Vista previa de WhatsApp">
      <span className="eyebrow">WHATSAPP · ENVÍO MANUAL</span><h2>{draft.title}</h2>
      <p><strong>Para:</strong> {draft.recipient} · {draft.phone}</p>
      <div className="installment-preview" style={{whiteSpace:'pre-wrap',overflowWrap:'anywhere'}}>{draft.message}</div>
      <p className="note">Verificá que el número corresponda al responsable autorizado. Se abrirá WhatsApp con el mensaje preparado; vos decidís si lo enviás. No se registra ni modifica ningún pago.</p>
      <div className="parent-actions"><button type="button" className="secondary" onClick={()=>setMessageTarget(null)}>Cerrar</button><a className="parent-wa" href={draft.url} target="_blank" rel="noopener noreferrer" referrerPolicy="no-referrer">Abrir WhatsApp</a></div>
    </section>}
    {attempt ? <section className="card payment-form" aria-label="Confirmación pendiente">
      <span className="eyebrow">REGISTRO PENDIENTE DE CONFIRMACIÓN</span><h2>Verificá este pago</h2>
      <p className="muted">{money(attempt.amount)} · {methods[attempt.method]} · {monthLabel(attempt.period)}</p>
      <p>Si se interrumpió la conexión, no vuelvas a cargar este pago desde cero. El reintento utiliza el mismo identificador.</p>
      {formError && <p className="error" role="alert">{formError}</p>}
      <div className="form-actions"><button className="secondary" disabled={saving} onClick={releaseAttempt}>Cerrar tras verificar</button><button className="primary" disabled={saving || !!storageError} onClick={() => void sendPayment(attempt, true)}>{saving ? 'Confirmando…' : 'Reintentar mismo pago'}</button></div>
    </section> : selected && <section className="card payment-form" ref={formRef}>
      <span className="eyebrow">REGISTRAR PAGO</span><h2>{selected.student_name}</h2><p className="muted">{selected.customer_name} · {monthLabel(period)}</p>
      <div className="installment-preview"><span>Saldo pendiente</span><strong>{money(selected.pending_amount)}</strong></div>
      <form onSubmit={save}>
        <fieldset disabled={saving || !storageReady || !!storageError}>
          <div className="form-grid"><div><label htmlFor="payment-amount">Importe recibido (Gs.)</label><input id="payment-amount" type="number" inputMode="numeric" min={1} max={selected.pending_amount} step={1} required value={amount} onChange={e => setAmount(e.target.value)} /><button type="button" className="secondary compact payment-full" onClick={() => setAmount(String(selected.pending_amount))}>Pagar saldo completo</button></div><div><label htmlFor="payment-method">Forma de pago</label><select id="payment-method" value={method} onChange={e => setMethod(e.target.value as Method)}>{Object.entries(methods).map(([value, label]) => <option key={value} value={value}>{label}</option>)}</select></div></div>
        </fieldset>
        {amountOk && <p className="payment-preview">Saldo después de este pago: <strong>{money(selected.pending_amount - payable)}</strong></p>}
        {formError && <p className="error" role="alert">{formError}</p>}
        <div className="form-actions"><button type="button" className="secondary" disabled={saving} onClick={() => { setSelectedId(null); setFormError(''); }}>Cancelar</button><button type="submit" className="primary" disabled={!amountOk || saving || loading || !!listError || !storageReady || !!storageError}>Confirmar pago</button></div>
      </form>
    </section>}
    <section className="card payment-list"><div className="section-heading"><div><h2>Mensualidades</h2><p className="muted">{loading ? 'Consultando…' : `${activeFocus ? visible.length : installments.length} cuotas ${activeFocus ? 'seleccionadas' : 'del período'}`}</p></div></div>
      {listError ? <p className="error" role="alert">{listError}</p> : loading ? <p className="muted" role="status">Consultando cuotas y movimientos…</p> : installments.length === 0 ? <p className="muted">No hay mensualidades para este período. Podés cambiar el mes o registrar un alumno.</p> : <>
        {!activeFocus && <div className="form-grid payment-filters"><div><label htmlFor="payment-search">Buscar alumno o responsable</label><input id="payment-search" type="search" value={search} onChange={e => setSearch(e.target.value)} placeholder="Nombre o WhatsApp" autoComplete="off" /></div><div><label htmlFor="payment-filter">Estado</label><select id="payment-filter" value={filter} onChange={e => setFilter(e.target.value as typeof filter)}><option value="all">Todas las cuotas</option><option value="pending">Con saldo pendiente</option><option value="paid">Pagadas</option></select></div></div>}
        {installments.length >= 1000 && <p className="note">La API puede limitar el listado a 1.000 cuotas.</p>}
        {visible.length === 0 ? <p className="muted search-empty">{activeFocus ? 'La cuota seleccionada no aparece en el listado. Podés volver a ver todos los alumnos.' : 'No hay cuotas que coincidan con la búsqueda.'}</p> : <div className="payment-rows">{visible.map(i => <article className="payment-row" key={i.installment_id}>
          <div className="payment-person"><strong>{i.student_name}</strong><span>{i.customer_name}</span><span>Vence: {dateLabel(i.due_on)}</span><span className={`payment-badge ${i.payment_status}`}>{statuses[i.payment_status]}</span></div>
          <div className="payment-balances"><div><span>Cuota</span><strong>{money(i.expected_amount)}</strong></div><div><span>Aplicado</span><strong>{money(i.applied_amount)}</strong></div><div><span>Pendiente</span><strong className={i.pending_amount > 0 ? 'pending' : 'paid-text'}>{money(i.pending_amount)}</strong></div></div>
          <div className="payment-action" style={{display:'flex',flexDirection:'column',gap:6}}>{i.pending_amount > 0 ? <><button type="button" className="primary compact" disabled={locked || !!storageError || !!selectedId} onClick={() => openPayment(i)}>Registrar pago</button>{whatsappPhone(i.customer_whatsapp) && <button type="button" className="secondary compact" disabled={!canPrepareMessage} onClick={()=>prepareMessage({kind:'reminder',installmentId:i.installment_id})}>Recordar por WhatsApp</button>}</> : <span className="paid-text">Cuota pagada</span>}</div>
        </article>)}</div>}
      </>}
    </section>
    <section className="card payment-list payment-history"><div className="section-heading"><div><h2>Historial de pagos</h2><p className="muted">Movimientos aplicados a las cuotas de {monthLabel(period)}.</p></div></div>
      {voidId && <section className="payment-void" ref={formRef}><h3>Anular pago</h3><p>{voidPayment ? `${voidPayment.student_name} · ${money(voidPayment.amount)}` : 'Movimiento seleccionado'}</p><p className="muted">El registro se conservará y se restablecerá el saldo pendiente.</p><form onSubmit={submitVoid}><label htmlFor="void-reason">Motivo de anulación</label><input id="void-reason" value={reason} onChange={e => setReason(e.target.value)} minLength={3} maxLength={200} required disabled={saving || voidUncertain} placeholder="Ej.: importe registrado por error" />{formError && <p className="error" role="alert">{formError}</p>}<div className="form-actions"><button type="button" className="secondary" disabled={saving} onClick={closeVoid}>{voidUncertain ? 'Cerrar y verificar' : 'Cancelar'}</button><button className="danger-button" disabled={saving || reason.trim().length < 3 || reason.trim().length > 200} type="submit">{saving ? 'Anulando…' : voidUncertain ? 'Reintentar anulación' : 'Confirmar anulación'}</button></div></form></section>}
      {listError ? <p className="muted">No se pudo consultar el historial.</p> : loading ? <p className="muted" role="status">Consultando historial…</p> : visiblePayments.length === 0 ? <p className="muted">Todavía no hay pagos registrados para estas cuotas.</p> : <>
        {payments.length >= 1000 && <p className="note">La API puede limitar el historial a 1.000 movimientos.</p>}
        <div className="payment-rows">{visiblePayments.map(p => <article className="history-row" key={`${p.payment_id}:${p.installment_id}`}><div className="payment-person"><strong>{p.student_name}</strong><span>{timeLabel(p.received_at)} · {methodLabel(p.method)}</span>{p.voided_at && <><span className="payment-badge voided">Anulado</span><span>Motivo: {p.void_reason || 'No indicado'} · {timeLabel(p.voided_at)}</span></>}</div><div className="history-amount" style={{maxWidth:'50%'}}><strong className={p.voided_at ? 'voided-amount' : 'paid-text'}>{money(p.applied_amount)}</strong>{!p.voided_at && installments.some(i => i.installment_id === p.installment_id && whatsappPhone(i.customer_whatsapp)) && <button type="button" className="secondary compact" disabled={!canPrepareMessage} onClick={()=>prepareMessage({kind:'confirmation',installmentId:p.installment_id,paymentId:p.payment_id})}>Avisar pago por WhatsApp</button>}{!p.voided_at && isOwner && <button type="button" className="secondary compact void-link" disabled={locked || !!selectedId} onClick={() => openVoid(p)}>Anular</button>}</div></article>)}</div>
      </>}
      <p className="note">La fecha del pago corresponde al momento del registro. Los pagos anulados no se suman al saldo aplicado.</p>
    </section>
  </section>;
}
