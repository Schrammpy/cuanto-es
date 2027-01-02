// Entrega 17B: pure helpers for selection and the 17A RPC contract.
export const BATCH_LIMIT = 20;
export const MAX_BATCH_BALANCE = 100_000_000;
export const PAYMENT_METHODS = ['cash', 'transfer', 'qr', 'other'] as const;
export type BatchMethod = typeof PAYMENT_METHODS[number];
export type PaymentFilter = 'all' | 'pending' | 'paid' | 'partial' | 'overdue' | 'today' | 'future';
export type BatchItem = { installment_id: string; expected_pending: number };
export type BatchAttempt = { kind: 'batch'; batchId: string; period: string; method: BatchMethod; items: BatchItem[] };
export type BatchReceipt = { batch_id: string; period: string; method: BatchMethod; payment_count: number; total_amount: number; payments: {installment_id: string; payment_id: string; amount: number}[]; replayed: boolean; voided_count: number };
export type SelectableQuota = { installment_id: string; period: string; due_on: string; pending_amount: number; applied_amount: number };
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const validId = (v: unknown): v is string => typeof v === 'string' && uuid.test(v);
function object(v: unknown): v is Record<string, unknown> { return !!v && typeof v === 'object' && !Array.isArray(v); }
export function isBatchMethod(v: unknown): v is BatchMethod { return typeof v === 'string' && (PAYMENT_METHODS as readonly string[]).includes(v); }
export function paraguayDay(now = new Date()) {
  const parts = new Intl.DateTimeFormat('en-CA', { timeZone:'America/Asuncion', year:'numeric', month:'2-digit', day:'2-digit' }).formatToParts(now);
  const get = (type: string) => parts.find(p => p.type === type)?.value ?? '';
  return `${get('year')}-${get('month')}-${get('day')}`;
}
export function matchesPaymentFilter(q: SelectableQuota, filter: PaymentFilter, today: string): boolean {
  const due = q.due_on.slice(0,10);
  if (filter === 'all') return true;
  if (filter === 'paid') return q.pending_amount === 0;
  if (!(q.pending_amount > 0)) return false;
  switch (filter) {
    case 'pending': return true;
    case 'partial': return q.applied_amount > 0;
    case 'overdue': return due < today;
    case 'today': return due === today;
    case 'future': return due > today;
  }
}
export function batchEligible(q: SelectableQuota, period: string): boolean {
  return validId(q.installment_id) && q.period === `${period}-01` && Number.isSafeInteger(q.pending_amount) && q.pending_amount > 0 && q.pending_amount <= MAX_BATCH_BALANCE;
}
export function makeBatchItems(quotas: readonly SelectableQuota[], ids: readonly string[], period: string): BatchItem[] | null {
  if (ids.length < 1 || ids.length > BATCH_LIMIT || new Set(ids.map(id => id.toLowerCase())).size !== ids.length) return null;
  const result: BatchItem[] = [];
  for (const id of ids) {
    const q = quotas.find(q => q.installment_id === id);
    if (!q || !batchEligible(q, period)) return null;
    result.push({ installment_id: id, expected_pending: q.pending_amount });
  }
  return result;
}
export const batchTotal = (items: readonly BatchItem[]) => items.reduce((sum, i) => sum + i.expected_pending, 0);
export function validBatchAttempt(v: unknown): v is BatchAttempt {
  if (!object(v) || v.kind !== 'batch' || !validId(v.batchId) || typeof v.period !== 'string' || !/^\d{4}-(0[1-9]|1[0-2])$/.test(v.period) || v.period < '2020-01' || v.period > '2100-12' || !isBatchMethod(v.method) || !Array.isArray(v.items) || v.items.length < 1 || v.items.length > BATCH_LIMIT) return false;
  const ids = new Set<string>();
  for (const i of v.items) {
    if (!object(i) || Object.keys(i).length !== 2 || !validId(i.installment_id) || typeof i.expected_pending !== 'number' || !Number.isSafeInteger(i.expected_pending) || i.expected_pending <= 0 || i.expected_pending > MAX_BATCH_BALANCE || ids.has(i.installment_id.toLowerCase())) return false;
    ids.add(i.installment_id.toLowerCase());
  }
  return true;
}
export function validBatchReceipt(v: unknown, attempt: BatchAttempt): v is BatchReceipt {
  if (!object(v) || v.batch_id !== attempt.batchId || v.period !== `${attempt.period}-01` || v.method !== attempt.method || v.payment_count !== attempt.items.length || v.total_amount !== batchTotal(attempt.items) || typeof v.replayed !== 'boolean' || typeof v.voided_count !== 'number' || !Number.isInteger(v.voided_count) || v.voided_count < 0 || v.voided_count > attempt.items.length || (!v.replayed && v.voided_count !== 0) || !Array.isArray(v.payments) || v.payments.length !== attempt.items.length) return false;
  const quotas = new Map(attempt.items.map(i => [i.installment_id, i.expected_pending]));
  const payments = new Set<string>();
  for (const p of v.payments) {
    if (!object(p) || !validId(p.installment_id) || !validId(p.payment_id) || payments.has(p.payment_id) || !quotas.has(p.installment_id) || p.amount !== quotas.get(p.installment_id)) return false;
    quotas.delete(p.installment_id); payments.add(p.payment_id);
  }
  return quotas.size === 0;
}
