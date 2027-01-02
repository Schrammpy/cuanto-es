// Entrega 17C-B. Validate the scalar JSON contract from 17C-A before exporting.
// No date/status recalculation from the dashboard and no client-side truncation.
import { paraguayDay, PAYMENT_METHODS, type BatchMethod } from './payment-batch';

const quotaKeys = ['quota_count','students_with_dues','paid_count','partial_count','unpaid_count','cancelled_count','overdue_count','expected_amount','applied_amount','pending_amount','overdue_amount','not_overdue_amount','cancelled_nominal_amount','pending_review_count'] as const;
const movementKeys = ['registered_count','registered_valid_count','registered_gross_amount','registered_voided_amount','registered_valid_amount','voided_in_period_count','voided_in_period_amount','linked_voided_count'] as const;
const methodKeys = ['registered_count','gross_amount','voided_amount','valid_amount'] as const;
const quotaStatuses = ['paid','partial','unpaid','cancelled'] as const;
export type QuotaStatus = typeof quotaStatuses[number];
export type ReportInstallment = { student_name: string; due_on: string; nominal_amount: number; expected_amount: number; applied_amount: number; pending_amount: number; status: QuotaStatus; overdue: boolean; pending_reviews: number };
export type ReportAllocation = { student_name: string; period: string; amount: number };
export type ReportPayment = { amount: number; method: BatchMethod; received_at: string; voided_at: string | null; registered_in_period: boolean; voided_in_period: boolean; applies_to_period: boolean; allocations: ReportAllocation[] };
export type ReportMethod = Record<typeof methodKeys[number],number> & {method:BatchMethod};
export type MonthlyReport = { version:1; business_name:string; period:string; generated_at:string; as_of_date:string; timezone:'America/Asuncion'; quota_summary:Record<typeof quotaKeys[number],number>; movement_summary:Record<typeof movementKeys[number],number>; methods:ReportMethod[]; installments:ReportInstallment[]; payments:ReportPayment[] };

const invalid = () => new Error('No pudimos verificar los datos del resumen. Actualiz\u00e1 e intent\u00e1 nuevamente; si persiste, contact\u00e1 con CuantoEs.');
function check(condition: unknown): asserts condition { if (!condition) throw invalid(); }
function record(v:unknown): Record<string,unknown> { check(v !== null && typeof v === 'object' && !Array.isArray(v)); return v as Record<string,unknown>; }
function list(v:unknown):unknown[] { check(Array.isArray(v)); return v; }
function integer(v:unknown):number { check(typeof v === 'number' && Number.isSafeInteger(v) && v>=0); return v; }
function sum(values:readonly number[]):number { return values.reduce((a,b)=>integer(a+b),0); }
function text(v:unknown):string { check(typeof v==='string' && v.trim().length>0 && v.length<=1000); return v; }
function flag(v:unknown):boolean { check(typeof v==='boolean'); return v; }
function date(v:unknown):string {
  check(typeof v==='string' && /^\d{4}-\d{2}-\d{2}$/.test(v));
  const d=new Date(v+'T12:00:00Z'); check(Number.isFinite(d.getTime()) && d.toISOString().slice(0,10)===v); return v;
}
function stamp(v:unknown):string { check(typeof v==='string' && /^\d{4}-\d{2}-\d{2}T.*(?:Z|[+-]\d{2}:\d{2})$/.test(v) && Number.isFinite(Date.parse(v))); return v; }
function method(v:unknown):BatchMethod { check(typeof v==='string' && (PAYMENT_METHODS as readonly string[]).includes(v)); return v as BatchMethod; }
function numbers<K extends string>(v:unknown,keys:readonly K[]):Record<K,number> { const r=record(v); return Object.fromEntries(keys.map(k=>[k,integer(r[k])])) as Record<K,number>; }
function equalNumbers<K extends string>(actual:Record<K,number>,expected:Record<K,number>) { for (const k of Object.keys(expected) as K[]) check(actual[k]===expected[k]); }
export function validReportMonth(v:string):boolean { return /^\d{4}-(0[1-9]|1[0-2])$/.test(v) && v>='2020-01' && v<='2100-12'; }
export const currentReportMonth = (now=new Date()) => paraguayDay(now).slice(0,7);
export const reportMoney = (value:number) => new Intl.NumberFormat('es-PY',{maximumFractionDigits:0}).format(value);
export const reportMonthLabel = (period:string) => new Intl.DateTimeFormat('es-PY',{month:'long',year:'numeric',timeZone:'UTC'}).format(new Date(period.slice(0,7)+'-01T12:00:00Z'));
export const reportDate = (value:string) => `${value.slice(8,10)}/${value.slice(5,7)}/${value.slice(0,4)}`;
const timestampFormat = new Intl.DateTimeFormat('es-PY',{timeZone:'America/Asuncion',year:'numeric',month:'2-digit',day:'2-digit',hour:'2-digit',minute:'2-digit',hourCycle:'h23'});
export function reportTimestamp(value:string):string { const parts=timestampFormat.formatToParts(new Date(value)); const p=(k:string)=>parts.find(x=>x.type===k)?.value??''; return `${p('day')}/${p('month')}/${p('year')} ${p('hour')}:${p('minute')}`; }
export const reportMethodLabel:Record<BatchMethod,string> = {cash:'Efectivo',transfer:'Transferencia',qr:'QR',other:'Otro'};
export const reportStatusLabel:Record<QuotaStatus,string> = {paid:'Pagada',partial:'Parcial',unpaid:'Pendiente',cancelled:'Cancelada'};

export function parseMonthlyReport(raw:unknown, requestedMonth:string):MonthlyReport {
  check(validReportMonth(requestedMonth));
  const r=record(raw);
  check(r.version===1 && r.timezone==='America/Asuncion' && r.period===requestedMonth+'-01');
  const period=date(r.period), as_of_date=date(r.as_of_date), generated_at=stamp(r.generated_at);
  const business_name=text(r.business_name);
  const quota_summary=numbers(r.quota_summary,quotaKeys);
  const movement_summary=numbers(r.movement_summary,movementKeys);
  const installments=list(r.installments).map((item):ReportInstallment=>{
    const q=record(item), status=q.status;
    check(typeof status==='string' && (quotaStatuses as readonly string[]).includes(status));
    const v:ReportInstallment={student_name:text(q.student_name),due_on:date(q.due_on),nominal_amount:integer(q.nominal_amount),expected_amount:integer(q.expected_amount),applied_amount:integer(q.applied_amount),pending_amount:integer(q.pending_amount),status:status as QuotaStatus,overdue:flag(q.overdue),pending_reviews:integer(q.pending_reviews)};
    check(v.nominal_amount>0 && sum([v.applied_amount,v.pending_amount])===v.expected_amount);
    check(v.status==='cancelled' ? v.expected_amount===0 : v.expected_amount===v.nominal_amount);
    check(v.status==='cancelled' || v.status===(v.pending_amount===0?'paid':v.applied_amount>0?'partial':'unpaid'));
    check(v.overdue===(v.status!=='cancelled' && v.pending_amount>0 && v.due_on<as_of_date));
    return v;
  });
  const q=quota_summary;
  check(q.students_with_dues<=installments.filter(i=>i.status!=='cancelled').length && (q.students_with_dues===0)===(installments.every(i=>i.status==='cancelled')));
  equalNumbers(q,{
    quota_count:installments.length,students_with_dues:q.students_with_dues,
    paid_count:installments.filter(i=>i.status==='paid').length,partial_count:installments.filter(i=>i.status==='partial').length,
    unpaid_count:installments.filter(i=>i.status==='unpaid').length,cancelled_count:installments.filter(i=>i.status==='cancelled').length,
    overdue_count:installments.filter(i=>i.overdue).length,expected_amount:sum(installments.map(i=>i.expected_amount)),applied_amount:sum(installments.map(i=>i.applied_amount)),pending_amount:sum(installments.map(i=>i.pending_amount)),overdue_amount:sum(installments.filter(i=>i.overdue).map(i=>i.pending_amount)),not_overdue_amount:sum(installments.filter(i=>!i.overdue).map(i=>i.pending_amount)),cancelled_nominal_amount:sum(installments.filter(i=>i.status==='cancelled').map(i=>i.nominal_amount)),pending_review_count:sum(installments.map(i=>i.pending_reviews))
  });
  const payments=list(r.payments).map((item):ReportPayment=>{
    const p=record(item);
    const allocations=list(p.allocations).map((item):ReportAllocation=>{
      const a=record(item), period=date(a.period), amount=integer(a.amount); check(period.endsWith('-01') && amount>0); return {student_name:text(a.student_name),period,amount};
    });
    const v:ReportPayment={amount:integer(p.amount),method:method(p.method),received_at:stamp(p.received_at),voided_at:p.voided_at===null?null:stamp(p.voided_at),registered_in_period:flag(p.registered_in_period),voided_in_period:flag(p.voided_in_period),applies_to_period:flag(p.applies_to_period),allocations};
    check(v.amount>0 && sum(allocations.map(a=>a.amount))===v.amount && (v.registered_in_period||v.voided_in_period||v.applies_to_period));
    check((!v.voided_in_period||v.voided_at!==null) && v.applies_to_period===allocations.some(a=>a.period===period)); return v;
  });
  const registered=payments.filter(p=>p.registered_in_period), valid=registered.filter(p=>p.voided_at===null), voided=payments.filter(p=>p.voided_in_period);
  equalNumbers(movement_summary,{registered_count:registered.length,registered_valid_count:valid.length,registered_gross_amount:sum(registered.map(p=>p.amount)),registered_voided_amount:sum(registered.filter(p=>p.voided_at!==null).map(p=>p.amount)),registered_valid_amount:sum(valid.map(p=>p.amount)),voided_in_period_count:voided.length,voided_in_period_amount:sum(voided.map(p=>p.amount)),linked_voided_count:payments.filter(p=>p.applies_to_period&&p.voided_at!==null).length});
  let linkedApplied=0;
  for(const p of payments) if(p.voided_at===null) for(const a of p.allocations) if(a.period===period) linkedApplied=integer(linkedApplied+a.amount);
  check(linkedApplied===q.applied_amount);
  const methods=list(r.methods).map((item):ReportMethod=>{const m=record(item);return {method:method(m.method),...numbers(m,methodKeys)};});
  check(methods.length===4 && new Set(methods.map(m=>m.method)).size===4);
  for(const m of methods){const ps=registered.filter(p=>p.method===m.method); equalNumbers<typeof methodKeys[number]>(m,{registered_count:ps.length,gross_amount:sum(ps.map(p=>p.amount)),voided_amount:sum(ps.filter(p=>p.voided_at!==null).map(p=>p.amount)),valid_amount:sum(ps.filter(p=>p.voided_at===null).map(p=>p.amount))});}
  return {version:1,business_name,period,generated_at,as_of_date,timezone:'America/Asuncion',quota_summary,movement_summary,methods,installments,payments};
}
