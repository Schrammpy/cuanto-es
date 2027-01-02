'use client';

import { useEffect, useRef, useState, type FormEvent } from 'react';
import { getBrowserClient } from '@/lib/supabase';
import type { PaymentFocus } from './school-navigation';
import { confirmationDraft, reminderDraft, whatsappPhone } from './whatsapp-message';
import { BATCH_LIMIT, batchEligible, batchTotal, isBatchMethod, makeBatchItems, matchesPaymentFilter, paraguayDay, validBatchAttempt, validBatchReceipt, type BatchAttempt, type BatchItem, type PaymentFilter } from './payment-batch';
import batchStyles from './payment-batch.module.css';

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
  const [filter, setFilter] = useState<PaymentFilter>('all');
  const [batchMode, setBatchMode] = useState(false);
  const [batchIds, setBatchIds] = useState<string[]>([]);
  const [batchReview, setBatchReview] = useState<BatchItem[] | null>(null);
  const [batchMethod, setBatchMethod] = useState<Method | ''>('');
  const [batchAttempt, setBatchAttempt] = useState<BatchAttempt | null>(null);
  const [reminderQueue, setReminderQueue] = useState<{ids: string[]; index: number; skipped: number} | null>(null);
  const [batchNotice, setBatchNotice] = useState('');
  const [today, setToday] = useState(paraguayDay);
  const batchRef = useRef<HTMLElement>(null);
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
    onNavigationLock(saving || selectedId || voidId || batchReview || reminderQueue ? `${userId}:${businessId}` : null);
    return () => onNavigationLock(null);
  }, [saving, selectedId, voidId, batchReview, reminderQueue, userId, businessId, onNavigationLock]);
  useEffect(() => { alive.current = true; return () => { alive.current = false; }; }, []);

  // Retain the request ID across reloads in the same tab, without storing student names or phone numbers.
  useEffect(() => {
    try {
      const raw = sessionStorage.getItem(storageKey);
      if (raw) {
        const parsed: unknown = JSON.parse(raw);
        if (validBatchAttempt(parsed)) { setBatchAttempt(parsed); setBatchMode(true); }
        else if (validAttempt(parsed)) setAttempt(parsed);
        else throw new Error('invalid pending request');
      }
      setStorageReady(true);
    } catch { setStorageError('No pudimos recuperar el control de reintentos de este navegador. Revisá el historial antes de registrar otro pago y contactá con CuantoEs.'); }
  }, [storageKey]);

  useEffect(() => {
    if (!visibleTab) return;
    let active = true;
    async function load() {
      setLoading(true); setListError(''); setLoadedFocusId(null); setMessageTarget(null);
      setBatchIds([]); setBatchReview(null); setReminderQueue(null); setToday(paraguayDay());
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
    if (!saving && !attempt && !batchAttempt && !voidUncertain) return;
    const warn = (event: BeforeUnloadEvent) => { event.preventDefault(); event.returnValue = ''; };
    window.addEventListener('beforeunload', warn);
    return () => window.removeEventListener('beforeunload', warn);
  }, [saving, attempt, batchAttempt, voidUncertain]);
  useEffect(() => { if (selectedId || voidId) formRef.current?.scrollIntoView({ block:'nearest', behavior:'smooth' }); }, [selectedId, voidId]);

  // Only a successful, fresh load for this exact shortcut can open a form.
  // Never send a payment here: confirmation remains in the existing form.
  useEffect(() => {
    if (!visibleTab || !focus || focus.handled || handledFocus.current === focus.id || loading || listError || loadedFocusId !== focus.id || (!storageReady && !storageError)) return;
    handledFocus.current = focus.id;
    if (storageError || attempt || batchAttempt || batchReview || reminderQueue || saving || voidId || selectedId || inFlight.current) {
      setNavigationNotice('No se abrió la nueva cuota: primero resolvé el formulario o el registro pendiente de confirmación. Después podés volver a la ficha.');
      onClearFocus(focus.id);
      return;
    }
    setSearch(''); setFilter('all'); setNavigationNotice(''); setBatchMode(false); setBatchIds([]); setBatchNotice('');
    const item = installments.find(i => i.installment_id === focus.installmentId && i.student_id === focus.studentId && i.period.slice(0, 7) === period);
    if (!item) {
      setNavigationNotice('La cuota seleccionada no está disponible en este listado. Puede estar cancelada o fuera de los registros cargados. No se abrió ningún pago.');
    } else if (focus.autoOpen && item.pending_amount > 0 && Number.isSafeInteger(item.pending_amount)) {
      setSelectedId(item.installment_id); setAmount(String(item.pending_amount)); setMethod('cash'); setFormError(''); setNotice('');
    }
    onFocusHandled(focus.id);
  }, [visibleTab, focus, loading, listError, loadedFocusId, storageReady, storageError, attempt, batchAttempt, batchReview, reminderQueue, saving, voidId, selectedId, installments, period, onClearFocus, onFocusHandled]);

  const selected = installments.find(i => i.installment_id === selectedId);
  // A refreshed list may no longer contain a previously selected installment.
  useEffect(() => {
    if (visibleTab && selectedId && !selected && !loading && !listError && !saving && !attempt) {
      setSelectedId(null); setAmount('');
      setNavigationNotice('La cuota ya no está disponible. Consultá el listado actualizado.');
    }
  }, [visibleTab, selectedId, selected, loading, listError, saving, attempt]);
  const voidPayment = payments.find(p => p.payment_id === voidId);
  const refresh = () => { setMessageTarget(null); setBatchIds([]); setBatchReview(null); setReminderQueue(null); setLoading(true); setReload(n => n + 1); };
  const locked = saving || !!attempt || !!batchAttempt || !!batchReview || !!reminderQueue || !!voidId || !storageReady || (!!focus && !focus.handled);
  const payable = Number(amount);
  const amountOk = !!selected && /^\d+$/.test(amount) && Number.isSafeInteger(payable) && payable > 0 && payable <= selected.pending_amount;
  const query = normal(search.trim());
  // A shortcut is an exact UUID filter, never a name/phone search (homonyms are possible).
  // If recovering an unrelated payment, do not hide its history behind a shortcut.
  const activeFocus = focus?.handled && !batchAttempt && (!attempt || attempt.installmentId === focus.installmentId) ? focus : null;
  const focusedInstallment = activeFocus ? installments.find(i => i.installment_id === activeFocus.installmentId && i.student_id === activeFocus.studentId) : undefined;
  const visible = activeFocus ? installments.filter(i => i.installment_id === activeFocus.installmentId && i.student_id === activeFocus.studentId) : installments.filter(i => matchesPaymentFilter(i, filter, today) && normal(`${i.student_name} ${i.customer_name} ${i.customer_whatsapp}`).includes(query));
  const visiblePayments = activeFocus ? payments.filter(p => p.installment_id === activeFocus.installmentId) : payments;
  const eligible = visible.filter(i => batchEligible(i, period));
  const selectedRows = eligible.filter(i => batchIds.includes(i.installment_id));
  const selectedItems = makeBatchItems(eligible, selectedRows.map(i => i.installment_id), period);
  const selectable = batchMode && !focus && !locked && !loading && !listError && !storageError && !selectedId && visibleTab;
  const canStartBatch = !focus && !locked && !loading && !listError && !storageError && !selectedId && visibleTab;
  const summary = installments.reduce((a, i) => ({ paid: a.paid + i.applied_amount, pending: a.pending + i.pending_amount, overdue: a.overdue + (matchesPaymentFilter(i,'overdue',today) ? i.pending_amount : 0), paidCount: a.paidCount + (i.pending_amount === 0 ? 1 : 0) }), {paid:0,pending:0,overdue:0,paidCount:0});
  const queueContact = reminderQueue ? installments.find(i => i.installment_id === reminderQueue.ids[reminderQueue.index] && i.period === `${period}-01`) : undefined;
  const queueDraft = queueContact && reminderQueue && visibleTab && !loading && !listError && !storageError && !saving && !attempt && !batchAttempt ? reminderDraft(queueContact, businessName) : null;
  useEffect(() => {
    if (!visibleTab) { setBatchIds([]); setBatchReview(null); setReminderQueue(null); return; }
    const tick = window.setInterval(() => setToday(paraguayDay()), 30000);
    return () => window.clearInterval(tick);
  }, [visibleTab]);
  useEffect(() => {
    // Do not retain a hidden selection if the date changes under a due-date filter.
    setBatchIds([]); setBatchReview(null); setReminderQueue(null);
  }, [today]);
  useEffect(() => { if (batchReview || reminderQueue || batchAttempt) batchRef.current?.scrollIntoView({block:'nearest',behavior:'smooth'}); }, [batchReview, reminderQueue, batchAttempt]);

  // Build the message from the currently authorized, loaded records, never from a pending payment attempt.
  const canPrepareMessage = visibleTab && !loading && !listError && !locked && !selectedId && !storageError && !batchMode;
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
    if (locked || batchMode || loading || i.pending_amount <= 0 || !Number.isSafeInteger(i.pending_amount)) return;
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
    if (!isOwner || locked || batchMode || selectedId || loading || p.voided_at) return;
    setMessageTarget(null); setLastConfirmed(null); setVoidId(p.payment_id); setReason(''); setVoidUncertain(false); setFormError(''); setNotice('');
  }
  async function submitVoid(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!isOwner || !voidId || attempt || batchAttempt || inFlight.current || reason.trim().length < 3 || reason.trim().length > 200) return;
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

  function resetSelection() {
    setBatchIds([]); setBatchReview(null); setReminderQueue(null); setBatchNotice(''); if (!attempt && !batchAttempt && !selectedId && !voidId) setFormError('');
  }
  function enterBatch() {
    if (!canStartBatch) return;
    resetSelection(); setBatchMode(true); setFilter('pending'); setMessageTarget(null); setLastConfirmed(null); setNotice('');
  }
  function leaveBatch() {
    if (saving || batchAttempt) return;
    resetSelection(); setBatchMode(false);
  }
  function toggleQuota(id: string) {
    if (!selectable || !eligible.some(i => i.installment_id === id)) return;
    setBatchNotice(''); setNotice('');
    setBatchIds(old => old.includes(id) ? old.filter(x => x !== id) : old.length < BATCH_LIMIT ? [...old, id] : old);
  }
  function reviewBatch() {
    if (!selectable || !selectedItems || selectedItems.length !== batchIds.length) return;
    setBatchReview(selectedItems); setBatchMethod(''); setFormError(''); setBatchNotice(''); setNotice('');
  }
  function clearBatchAttempt(a: BatchAttempt): boolean {
    try {
      const raw = sessionStorage.getItem(storageKey);
      const current: unknown = raw ? JSON.parse(raw) : null;
      if (!validBatchAttempt(current) || current.batchId !== a.batchId) throw new Error('pending batch mismatch');
      sessionStorage.removeItem(storageKey); setBatchAttempt(null); return true;
    } catch {
      setStorageError('No pudimos limpiar el control del lote. No registres otro pago hasta verificar el historial con CuantoEs.'); return false;
    }
  }
  async function sendBatch(a: BatchAttempt, recovering: boolean) {
    if (inFlight.current || storageError || !validBatchAttempt(a)) return;
    inFlight.current = true; setSaving(true); setFormError(''); setNotice(''); setBatchNotice(''); setMessageTarget(null); setLastConfirmed(null);
    try {
      const {data,error} = await getBrowserClient().rpc('cuantoes_escolar_record_payment_batch', {
        p_business_id: businessId, p_period: `${a.period}-01`, p_method: a.method, p_batch_id: a.batchId, p_items: a.items,
      });
      if (!alive.current) return;
      if (error) {
        // Only release a FIRST attempt after a definitive, transactional rejection.
        // On recovery keep the identifier, even if permission or payload is now rejected.
        if (!recovering && (error.code === '22023' || error.code === '42501')) {
          if (clearBatchAttempt(a)) setBatchNotice(error.code === '42501' ? 'Tu cuenta no tiene permiso para registrar estos pagos. No se registró el lote.' : 'El servidor rechazó el lote completo. No se registró ningún pago. Consultá los saldos actualizados y seleccioná nuevamente.');
          else setFormError('No pudimos liberar el lote rechazado. Revisá el historial.');
        } else setFormError(`No pudimos confirmar el lote (${error.code || 'API'}). Reintentá exactamente el mismo registro o verificá el historial antes de continuar.`);
        refresh(); onChanged(); return;
      }
      if (!validBatchReceipt(data, a)) {
        setFormError('La respuesta no confirma el lote completo. Reintentá el mismo registro; no vuelvas a seleccionarlo.'); refresh(); onChanged(); return;
      }
      const cleared = clearBatchAttempt(a);
      setBatchMode(true);
      if (cleared) {
        const text = data.replayed ? `Lote recuperado: ${data.payment_count} pagos por ${money(data.total_amount)}. No se duplicaron registros.` : `${data.payment_count} pagos registrados por ${money(data.total_amount)}.`;
        setNotice(`${text} ${monthLabel(a.period)}.${data.voided_count ? ` Atención: ${data.voided_count} de esos movimientos fueron anulados posteriormente. Revisá el historial y los saldos actuales.` : ''}`);
      } else setFormError('El servidor confirmó el lote, pero no se pudo limpiar el control local. Verificá el historial antes de continuar.');
      refresh(); onChanged();
    } catch {
      if (alive.current) { setFormError('No pudimos confirmar el lote. Conservamos su identificador y los importes para reintentar sin duplicar pagos.'); refresh(); onChanged(); }
    } finally { inFlight.current = false; if (alive.current) setSaving(false); }
  }
  async function confirmBatch(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!batchReview || !isBatchMethod(batchMethod) || !storageReady || storageError || saving || inFlight.current || attempt || batchAttempt || loading || listError || !visibleTab || focus || voidId || selectedId || reminderQueue) return;
    // The snapshot on the confirmation screen must match the loaded balances exactly.
    const current = makeBatchItems(eligible, batchReview.map(i=>i.installment_id), period);
    if (!current || JSON.stringify(current) !== JSON.stringify(batchReview)) { resetSelection(); setBatchNotice('Cambió la lista. Actualizá y volvé a seleccionar.'); refresh(); return; }
    try {
      if (sessionStorage.getItem(storageKey)) { setFormError('Hay un registro pendiente. Recargá para recuperarlo antes de continuar.'); return; }
      const a: BatchAttempt = { kind:'batch', batchId:crypto.randomUUID(), period, method:batchMethod, items:batchReview };
      if (!validBatchAttempt(a)) { setFormError('La selección no es válida. No se envió ningún pago.'); return; }
      // Persist before RPC, sharing the same retry slot as the individual flow.
      sessionStorage.setItem(storageKey, JSON.stringify(a)); setBatchAttempt(a); setBatchReview(null); setBatchIds([]);
      await sendBatch(a, false);
    } catch { setStorageError('No pudimos preparar el lote seguro. No se envió un nuevo registro.'); }
  }
  function releaseBatch() {
    if (!batchAttempt || saving || loading || !!listError || batchAttempt.period !== period || payments.length >= 1000 || !window.confirm('¿Ya verificaste en el historial de este mes cada movimiento del lote? Si fue registrado, no lo cargues otra vez. ¿Cerrar el reintento?')) return;
    if (clearBatchAttempt(batchAttempt)) { setFormError(''); refresh(); onChanged(); }
  }
  function startReminders() {
    if (!selectable || !selectedRows.length) return;
    const ids = selectedRows.filter(i => reminderDraft(i,businessName) !== null).map(i => i.installment_id);
    if (!ids.length) { setBatchNotice('No hay números de WhatsApp válidos en la selección.'); return; }
    setReminderQueue({ids,index:0,skipped:selectedRows.length-ids.length}); setBatchNotice(''); setNotice(''); setMessageTarget(null);
  }
  function nextReminder() {
    if (!reminderQueue) return;
    if (reminderQueue.index + 1 >= reminderQueue.ids.length) {
      setReminderQueue(null); setBatchIds([]); setBatchNotice('Terminaste de revisar los recordatorios. CuantoEs no confirma ni registra su envío.');
    } else setReminderQueue({...reminderQueue,index:reminderQueue.index+1});
  }

  return <section className="payment-section" aria-label="Gestión de cobros">
    <div className="section-heading"><div><h2>Cobros</h2><p className="muted">Registrá y consultá los pagos de {monthLabel(period)}.</p></div><button className="secondary compact" disabled={loading || saving || !!batchReview} onClick={()=>{setBatchNotice(''); refresh();}}>Actualizar</button></div>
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
    {batchNotice && <p className="note" role="status">{batchNotice}</p>}
    {batchAttempt && <section className="card payment-form" ref={batchRef} aria-label="Lote pendiente de confirmación">
      <span className="eyebrow">REGISTRO PENDIENTE DE CONFIRMACIÓN</span><h2>Verificá este grupo de pagos</h2>
      <div className="installment-preview"><strong>{batchAttempt.items.length} pagos · {money(batchTotal(batchAttempt.items))}</strong><span>{monthLabel(batchAttempt.period)} · {methods[batchAttempt.method]}</span></div>
      <p className="note">Si se interrumpió la conexión, reintentá este mismo grupo. No cargues otro pago antes de resolverlo. Conservá esta pestaña; el reintento se guarda en ella.</p>
      <div className={batchStyles.previewRows}>{batchAttempt.items.map(i=><div key={i.installment_id} className={batchStyles.previewRow}><span>{installments.find(q=>q.installment_id===i.installment_id)?.student_name ?? 'Cuota del lote'}</span><strong>{money(i.expected_pending)}</strong></div>)}</div>
      {formError && <p className="error" role="alert">{formError}</p>}
      <p className="note">Para cerrar sin reintentar, consultá el historial completo del período del lote. Si no está visible o la API limita sus resultados, reintentá o contactá con CuantoEs.</p>
      <div className="form-actions"><button type="button" className="secondary" disabled={saving || !!storageError || loading || !!listError || batchAttempt.period!==period || payments.length>=1000} onClick={releaseBatch}>Cerrar tras verificar historial</button><button type="button" className="primary" disabled={saving || !!storageError || !storageReady} onClick={()=>void sendBatch(batchAttempt,true)}>{saving?'Confirmando…':'Reintentar mismo grupo'}</button></div>
    </section>}
    {batchReview && !batchAttempt && <section className="card payment-form" ref={batchRef} aria-label="Confirmar pagos múltiples">
      <span className="eyebrow">REGISTRAR PAGOS MÚLTIPLES</span><h2>Confirmá los pagos recibidos</h2>
      <p className="muted">{batchReview.length} cuotas de {monthLabel(period)}. Se registrará solo el saldo pendiente de cada una.</p>
      <div className={batchStyles.previewRows}>{batchReview.map(i=><div key={i.installment_id} className={batchStyles.previewRow}><span>{installments.find(q=>q.installment_id===i.installment_id)?.student_name ?? 'Cuota'}</span><strong>{money(i.expected_pending)}</strong></div>)}</div>
      <div className="installment-preview"><span>Total a registrar</span><strong>{money(batchTotal(batchReview))}</strong></div>
      <form onSubmit={confirmBatch}>
        <label htmlFor="batch-method">Medio de pago de todo el grupo</label><select id="batch-method" value={batchMethod} onChange={e=>setBatchMethod(e.target.value as Method|'')} required disabled={saving}><option value="">Seleccioná el medio de pago</option>{Object.entries(methods).map(([value,label])=><option key={value} value={value}>{label}</option>)}</select>
        <p className="note">Confirmá únicamente pagos que ya recibiste. Si tienen distintos medios de pago, registralos en grupos separados. Los nuevos pagos parciales se registran individualmente.</p>
        {formError && <p className="error" role="alert">{formError}</p>}
        <div className="form-actions"><button type="button" className="secondary" disabled={saving} onClick={()=>{setBatchReview(null);setFormError('');}}>Volver a la selección</button><button type="submit" className="primary" disabled={saving || !batchMethod || loading || !!listError || !!storageError || !storageReady}>Confirmar {batchReview.length} pagos</button></div>
      </form>
    </section>}
    {reminderQueue && <section className="card payment-form" ref={batchRef} aria-label="Recordatorios seleccionados">
      <span className="eyebrow">WHATSAPP · ENVÍO MANUAL</span><h2>Recordatorio {reminderQueue.index+1} de {reminderQueue.ids.length}</h2>
      {reminderQueue.skipped>0 && <p className="note">{reminderQueue.skipped} cuotas omitidas por falta de número válido.</p>}
      {queueDraft ? <><p><strong>{queueDraft.title}</strong><br/>Para: {queueDraft.recipient} · {queueDraft.phone}</p><div className={`installment-preview ${batchStyles.message}`}>{queueDraft.message}</div><p className="note">Verificá el destinatario y el saldo antes de enviar. El mensaje se basa en la última consulta. Si hubo cambios, cerrá y actualizá. Cada envío se confirma en WhatsApp, no en CuantoEs.</p><a className="parent-wa" href={queueDraft.url} target="_blank" rel="noopener noreferrer" referrerPolicy="no-referrer">Abrir WhatsApp</a></> : <p className="note">Este recordatorio ya no está disponible. Podés omitirlo.</p>}
      <div className="form-actions"><button type="button" className="secondary" onClick={()=>setReminderQueue(null)}>Cerrar</button><button type="button" className="primary" onClick={nextReminder}>{reminderQueue.index+1===reminderQueue.ids.length?'Finalizar':'Siguiente recordatorio'}</button></div>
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
        {!activeFocus && <>
          <div className={batchStyles.summary} aria-label="Resumen de las cuotas cargadas"><div className={batchStyles.metric}><span>Aplicado</span><strong className="paid-text">{money(summary.paid)}</strong></div><div className={batchStyles.metric}><span>Pendiente</span><strong className="pending">{money(summary.pending)}</strong></div><div className={batchStyles.metric}><span>Saldo vencido</span><strong className={batchStyles.overdue}>{money(summary.overdue)}</strong></div><div className={batchStyles.metric}><span>Cuotas pagadas</span><strong>{summary.paidCount}/{installments.length}</strong></div></div>
          <div className="form-grid payment-filters"><div><label htmlFor="payment-search">Buscar alumno o responsable</label><input id="payment-search" type="search" value={search} onChange={e => {setSearch(e.target.value);resetSelection();}} placeholder="Nombre o WhatsApp" autoComplete="off" disabled={!!batchReview || !!reminderQueue || saving}/></div><div><label htmlFor="payment-filter">Estado</label><select id="payment-filter" value={filter} onChange={e => {setFilter(e.target.value as PaymentFilter);resetSelection();}} disabled={!!batchReview || !!reminderQueue || saving}><option value="all">Todas las cuotas</option><option value="pending">Con saldo pendiente</option><option value="paid">Pagadas</option><option value="partial">Pagos parciales</option><option value="overdue">Vencidas (incluye parciales)</option><option value="today">Vencen hoy</option><option value="future">Próximas a vencer</option></select></div></div>
          {!batchMode ? <div className={batchStyles.modeBar}><p>Registrá varios pagos o prepará recordatorios desde una sola lista.</p><button type="button" className="primary compact" disabled={!canStartBatch} onClick={enterBatch}>Seleccionar varios</button></div> : <>
            <div className={batchStyles.modeBar}><p><strong>Selección múltiple</strong> · Hasta {BATCH_LIMIT} cuotas por grupo.</p><button type="button" className="secondary compact" disabled={saving || !!batchAttempt || !!batchReview || !!reminderQueue} onClick={leaveBatch}>Volver a cobros individuales</button></div>
            <div className={batchStyles.selectionBar}><button type="button" className="secondary compact" disabled={!selectable || eligible.length===0} onClick={()=>{setBatchIds(eligible.slice(0,BATCH_LIMIT).map(i=>i.installment_id));setBatchNotice('');}}>{eligible.length>BATCH_LIMIT?`Seleccionar primeras ${BATCH_LIMIT}`:`Seleccionar pendientes (${eligible.length})`}</button><button type="button" className="secondary compact" disabled={!selectable || !batchIds.length} onClick={()=>setBatchIds([])}>Limpiar selección</button><span className="muted">{selectedRows.length}/{BATCH_LIMIT}</span></div>
          </>}
        </>}
        {installments.length >= 1000 && <p className="note">La API puede limitar el listado a 1.000 cuotas.</p>}
        {visible.length === 0 ? <p className="muted search-empty">{activeFocus ? 'La cuota seleccionada no aparece en el listado. Podés volver a ver todos los alumnos.' : 'No hay cuotas que coincidan con la búsqueda.'}</p> : batchMode && !focus ? <>
          <div className="payment-rows">{visible.map(i=>{const checked=batchIds.includes(i.installment_id);const disabled=!selectable||!batchEligible(i,period)||(!checked&&batchIds.length>=BATCH_LIMIT);return <article className={`${batchStyles.batchRow}${checked?` ${batchStyles.checked}`:''}`} key={i.installment_id}>
            {i.pending_amount>0 ? <input type="checkbox" id={`batch-${i.installment_id}`} checked={checked} disabled={disabled} onChange={()=>toggleQuota(i.installment_id)}/>:<span className="paid-text" aria-label="Pagado">✓</span>}
            <label htmlFor={`batch-${i.installment_id}`}><span><strong>{i.student_name}</strong><span className={batchStyles.personDetails}>{i.customer_name} · {statuses[i.payment_status]}</span><span className={batchStyles.personDetails}>Vence {dateLabel(i.due_on)}{i.payment_status==='partial'&&i.due_on.slice(0,10)<today?' · Vencida':''}</span></span></label>
            <div className={batchStyles.balance}><strong className={i.pending_amount===0?'paid-text':'pending'}>{money(i.pending_amount===0?i.applied_amount:i.pending_amount)}</strong><small>{i.pending_amount===0?'Abonado':'Saldo'}</small>{i.pending_amount>0&&!batchEligible(i,period)&&<small>Solo individual</small>}</div>
          </article>;})}</div>
          {selectedRows.length>0 && <div className={batchStyles.actionBar}><div className={batchStyles.actionBarTop}><span>{selectedRows.length} cuotas seleccionadas</span><strong>{money(selectedItems?batchTotal(selectedItems):0)}</strong></div><div className={batchStyles.actions}><button type="button" className="primary" disabled={!selectable||!selectedItems} onClick={reviewBatch}>Registrar {selectedRows.length} pagos</button><button type="button" className="secondary" disabled={!selectable||!selectedRows.length} onClick={startReminders}>Preparar recordatorios ({selectedRows.length})</button></div></div>}
        </> : <div className="payment-rows">{visible.map(i => <article className="payment-row" key={i.installment_id}>
          <div className="payment-person"><strong>{i.student_name}</strong><span>{i.customer_name}</span><span>Vence: {dateLabel(i.due_on)}</span><span className={`payment-badge ${i.payment_status}`}>{statuses[i.payment_status]}</span>{i.pending_amount>0&&i.payment_status==='partial'&&i.due_on.slice(0,10)<today&&<span className={batchStyles.overdue}>Cuota vencida</span>}</div>
          <div className="payment-balances"><div><span>Cuota</span><strong>{money(i.expected_amount)}</strong></div><div><span>Aplicado</span><strong>{money(i.applied_amount)}</strong></div><div><span>Pendiente</span><strong className={i.pending_amount > 0 ? 'pending' : 'paid-text'}>{money(i.pending_amount)}</strong></div></div>
          <div className="payment-action" style={{display:'flex',flexDirection:'column',gap:6}}>{i.pending_amount > 0 ? <><button type="button" className="primary compact" disabled={locked || !!storageError || !!selectedId} onClick={() => openPayment(i)}>Registrar pago</button>{whatsappPhone(i.customer_whatsapp) && <button type="button" className="secondary compact" disabled={!canPrepareMessage} onClick={()=>prepareMessage({kind:'reminder',installmentId:i.installment_id})}>Recordar por WhatsApp</button>}</> : <span className="paid-text">Cuota pagada</span>}</div>
        </article>)}</div>}
      </>}
    </section>
    <section className="card payment-list payment-history"><div className="section-heading"><div><h2>Historial de pagos</h2><p className="muted">Movimientos aplicados a las cuotas de {monthLabel(period)}.</p></div></div>
      {voidId && <section className="payment-void" ref={formRef}><h3>Anular pago</h3><p>{voidPayment ? `${voidPayment.student_name} · ${money(voidPayment.amount)}` : 'Movimiento seleccionado'}</p><p className="muted">El registro se conservará y se restablecerá el saldo pendiente.</p><form onSubmit={submitVoid}><label htmlFor="void-reason">Motivo de anulación</label><input id="void-reason" value={reason} onChange={e => setReason(e.target.value)} minLength={3} maxLength={200} required disabled={saving || voidUncertain} placeholder="Ej.: importe registrado por error" />{formError && <p className="error" role="alert">{formError}</p>}<div className="form-actions"><button type="button" className="secondary" disabled={saving} onClick={closeVoid}>{voidUncertain ? 'Cerrar y verificar' : 'Cancelar'}</button><button className="danger-button" disabled={saving || reason.trim().length < 3 || reason.trim().length > 200} type="submit">{saving ? 'Anulando…' : voidUncertain ? 'Reintentar anulación' : 'Confirmar anulación'}</button></div></form></section>}
      {listError ? <p className="muted">No se pudo consultar el historial.</p> : loading ? <p className="muted" role="status">Consultando historial…</p> : visiblePayments.length === 0 ? <p className="muted">Todavía no hay pagos registrados para estas cuotas.</p> : <>
        {payments.length >= 1000 && <p className="note">La API puede limitar el historial a 1.000 movimientos.</p>}
        <div className="payment-rows">{visiblePayments.map(p => <article className="history-row" key={`${p.payment_id}:${p.installment_id}`}><div className="payment-person"><strong>{p.student_name}</strong><span>{timeLabel(p.received_at)} · {methodLabel(p.method)}</span>{p.voided_at && <><span className="payment-badge voided">Anulado</span><span>Motivo: {p.void_reason || 'No indicado'} · {timeLabel(p.voided_at)}</span></>}</div><div className="history-amount" style={{maxWidth:'50%'}}><strong className={p.voided_at ? 'voided-amount' : 'paid-text'}>{money(p.applied_amount)}</strong>{!p.voided_at && installments.some(i => i.installment_id === p.installment_id && whatsappPhone(i.customer_whatsapp)) && <button type="button" className="secondary compact" disabled={!canPrepareMessage} onClick={()=>prepareMessage({kind:'confirmation',installmentId:p.installment_id,paymentId:p.payment_id})}>Avisar pago por WhatsApp</button>}{!p.voided_at && isOwner && <button type="button" className="secondary compact void-link" disabled={locked || !!selectedId || batchMode || loading || !!listError || !!storageError} onClick={() => openVoid(p)}>Anular</button>}</div></article>)}</div>
      </>}
      <p className="note">La fecha del pago corresponde al momento del registro. Los pagos anulados no se suman al saldo aplicado.</p>
    </section>
  </section>;
}
