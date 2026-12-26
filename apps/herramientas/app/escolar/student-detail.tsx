'use client';

import { useEffect, useRef, useState, type FormEvent } from 'react';
import { getBrowserClient } from '@/lib/supabase';
import type { Student } from './student-manager';
import type { PaymentTarget } from './school-navigation';
import styles from './student-detail.module.css';

type Installment = {
  installment_id: string; contract_id: string; period: string; due_on: string;
  expected_amount: number; applied_amount: number; pending_amount: number;
  payment_status: 'paid' | 'partial' | 'overdue' | 'pending' | 'cancelled';
  payment_count: number; pending_review: boolean; cancelled_at: string | null;
};
type Props = {
  businessId: string; student: Student; initialYear: number; active: boolean;
  isOwner: boolean; refreshing: boolean; onBack: () => void; onChanged: () => void;
  onGoToPayments: (target: PaymentTarget) => void; onGoToParents: (studentId: string) => void;
};
type Mode = 'edit' | 'adjust' | 'deactivate';
type Form = { name: string; school: string; guardian: string; phone: string; from: string; fee: string; due: string; reason: string; confirmed: boolean };
const money = (n: number) => `Gs. ${new Intl.NumberFormat('es-PY', { maximumFractionDigits: 0 }).format(n)}`;
const month = (s: string) => new Intl.DateTimeFormat('es-PY', { month: 'long', year: 'numeric', timeZone: 'UTC' }).format(new Date(`${s.slice(0, 7)}-01T12:00:00Z`));
const date = (s: string) => new Intl.DateTimeFormat('es-PY', { day: '2-digit', month: '2-digit', year: 'numeric', timeZone: 'UTC' }).format(new Date(`${s.slice(0, 10)}T12:00:00Z`));
const monthValid = (s: string) => /^(20[2-9]\d|2100)-(0[1-9]|1[0-2])$/.test(s);
function localToday() {
  const parts = new Intl.DateTimeFormat('en-CA', { timeZone: 'America/Asuncion', year: 'numeric', month: '2-digit', day: '2-digit' }).formatToParts(new Date());
  return ['year','month','day'].map(t => parts.find(p => p.type === t)?.value ?? '').join('-');
}
function nextMonth() {
  const [y,m] = localToday().split('-').map(Number);
  return `${m === 12 ? y+1 : y}-${String(m === 12 ? 1 : m+1).padStart(2,'0')}`;
}
function normalizePhone(s: string) {
  const n = s.replace(/[\s()+.\-]/g, '');
  if (/^09\d{8}$/.test(n)) return `+595${n.slice(1)}`;
  if (/^9\d{8}$/.test(n)) return `+595${n}`;
  if (/^5959\d{8}$/.test(n)) return `+${n}`;
  return '';
}
function firstFuture(s: Student) {
  const next = nextMonth();
  const start = s.starts_on?.slice(0,7) ?? next;
  return start > next ? start : next;
}
function makeForm(s: Student): Form {
  return { name: s.student_name, school: s.school ?? '', guardian: s.customer_name, phone: s.customer_whatsapp,
    from: firstFuture(s), fee: String(s.monthly_fee ?? ''), due: String(s.due_day ?? 5), reason: '', confirmed: false };
}
function status(i: Installment) {
  if (i.payment_status === 'cancelled') return ['Cancelada', 'cancelled'];
  if (i.payment_status === 'paid') return ['Pagado', 'paid'];
  const today = localToday();
  if (i.due_on < today) return [i.applied_amount > 0 ? 'Parcial vencida' : 'Vencida', 'overdue'];
  if (i.due_on === today) return ['Vence hoy', 'partial'];
  return i.applied_amount > 0 ? ['Pago parcial', 'partial'] : ['Por vencer', 'pending'];
}

export default function StudentDetail({ businessId, student, initialYear, active, isOwner, refreshing, onBack, onChanged, onGoToPayments, onGoToParents }: Props) {
  const [year,setYear] = useState(initialYear);
  const [rows,setRows] = useState<Installment[]>([]);
  const [loading,setLoading] = useState(true);
  const [loadError,setLoadError] = useState('');
  const [reload,setReload] = useState(0);
  const [mode,setMode] = useState<Mode | null>(null);
  const [form,setForm] = useState<Form>(()=>makeForm(student));
  const [saving,setSaving] = useState(false);
  const [error,setError] = useState('');
  const [notice,setNotice] = useState('');
  const [warning,setWarning] = useState('');
  const [expanded,setExpanded] = useState<string | null>(null);
  const lock = useRef(false);
  const alive = useRef(true);
  const formRef = useRef<HTMLElement>(null);
  useEffect(()=>{alive.current=true; return ()=>{alive.current=false;};},[]);
  useEffect(()=>{
    if (!active) return;
    let live = true;
    setLoading(true); setLoadError('');
    void (async()=>{
      try {
        const {data,error} = await getBrowserClient().rpc('cuantoes_escolar_student_installments', {p_business_id: businessId,p_student_id: student.student_id,p_year: year});
        if (!live) return;
        if (error || !Array.isArray(data)) throw new Error(error?.code ?? 'API');
        setRows(data as Installment[]);
      } catch { if (live) {setRows([]);setLoadError('No pudimos consultar las mensualidades. Volvé a intentar.');} }
      finally {if(live)setLoading(false);}
    })();
    return ()=>{live=false;};
  },[active,businessId,student.student_id,year,reload]);
  useEffect(()=>{if(mode)formRef.current?.scrollIntoView({behavior:'smooth',block:'start'});},[mode]);
  useEffect(()=>{if(!saving)return;const warn=(e:BeforeUnloadEvent)=>{e.preventDefault();e.returnValue='';};window.addEventListener('beforeunload',warn);return()=>window.removeEventListener('beforeunload',warn);},[saving]);
  function set<K extends keyof Form>(key:K,value:Form[K]) {setForm(f=>({...f,[key]:value, ...(key==='confirmed'?{}:{confirmed:false})}));}
  function start(next:Mode) {setMode(next);setForm(makeForm(student));setError('');setNotice('');setWarning('');}
  function close() {if(lock.current)return;setMode(null);setError('');}
  function reloadAll() {setLoading(true);setReload(n=>n+1);onChanged();}
  const guardianChanged = form.guardian.trim() !== student.customer_name || normalizePhone(form.phone) !== normalizePhone(student.customer_whatsapp);
  const validEdit = form.name.trim().length>=2 && form.name.trim().length<=120 && form.school.trim().length<=160 && form.guardian.trim().length>=2 && form.guardian.trim().length<=120 && !!normalizePhone(form.phone) && (!guardianChanged || form.confirmed);
  const validFrom = monthValid(form.from) && form.from >= nextMonth();
  const fee = Number(form.fee), due = Number(form.due);
  const canAdjust = isOwner && student.student_active && !!student.contract_id && !!student.ends_on && firstFuture(student) <= student.ends_on.slice(0,7);
  const validAdjust = canAdjust && validFrom && form.from >= firstFuture(student) && form.from <= (student.ends_on?.slice(0,7) ?? '') && Number.isSafeInteger(fee) && fee>=1 && fee<=100000000 && Number.isInteger(due) && due>=1 && due<=28 && form.confirmed;
  const validDeactivate = isOwner && student.student_active && validFrom && form.reason.trim().length>=3 && form.reason.trim().length<=200 && form.confirmed;
  const allowed = mode==='edit' ? validEdit : mode==='adjust' ? validAdjust : mode==='deactivate' ? validDeactivate : false;
  async function save(e:FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if(lock.current || !mode || !allowed || refreshing || loading || loadError) return;
    const operation=mode;
    lock.current=true;setSaving(true);setError('');setNotice('');setWarning('');
    try {
      const sb=getBrowserClient();
      const ids={p_business_id:businessId,p_student_id:student.student_id};
      const result=operation==='edit'
        ? await sb.rpc('cuantoes_escolar_update_student',{...ids,p_student_name:form.name.trim(),p_school:form.school.trim()||null,p_customer_name:form.guardian.trim(),p_whatsapp:form.phone.trim(),p_confirm_guardian_change:guardianChanged&&form.confirmed})
        : operation==='adjust'
          ? await sb.rpc('cuantoes_escolar_adjust_future_installments',{...ids,p_contract_id:student.contract_id,p_from_period:`${form.from}-01`,p_monthly_fee:fee,p_due_day:due})
          : await sb.rpc('cuantoes_escolar_deactivate_student',{...ids,p_from_period:`${form.from}-01`,p_reason:form.reason.trim()});
      if(!alive.current)return;
      if(result.error){
        if(result.error.code==='22023'||result.error.code==='42501'){
          setError(result.error.code==='42501'?'Tu cuenta no tiene permiso para esta operación.':result.error.message || 'Revisá los datos e intentá nuevamente.');return;
        }
        throw new Error('unconfirmed');
      }
      const data=result.data as Record<string,unknown> | null;
      if(!data || typeof data!=='object' || Array.isArray(data))throw new Error('unconfirmed');
      if(operation==='edit'){
        if(data.student_id!==student.student_id||typeof data.guardian_changed!=='boolean')throw new Error('unconfirmed');
        setNotice(data.guardian_changed?'Datos actualizados. Los accesos del responsable anterior fueron revocados para este alumno. Generá una nueva invitación en Padres.':'Datos del alumno actualizados correctamente.');
      }else if(operation==='adjust'){
        if(typeof data.updated!=='number'||typeof data.skipped!=='number'||typeof data.unchanged!=='number')throw new Error('unconfirmed');
        setNotice(`${data.updated} cuota(s) actualizada(s), ${data.unchanged} sin cambios y ${data.skipped} protegida(s) por pagos o solicitudes. Los importes históricos se conservaron.`);
      }else{
        if(typeof data.cancelled!=='number'||typeof data.already_inactive!=='boolean')throw new Error('unconfirmed');
        setNotice(data.already_inactive?'El alumno ya estaba inactivo.':`Alumno dado de baja. ${data.cancelled} cuota(s) futura(s) cancelada(s). Se conservó el historial.`);
      }
      setMode(null);reloadAll();
    }catch{
      if(alive.current){setMode(null);setWarning('No pudimos confirmar el resultado de la operación. Consultá la ficha actualizada antes de volver a modificarla.');reloadAll();}
    }finally{lock.current=false;if(alive.current)setSaving(false);}
  }
  const currentRows=loading||loadError?[]:rows;
  const today=localToday();
  const totals=currentRows.filter(i=>i.payment_status!=='cancelled').reduce((a,i)=>({expected:a.expected+Number(i.expected_amount),applied:a.applied+Number(i.applied_amount),pending:a.pending+Number(i.pending_amount),overdue:a.overdue+(i.due_on<today?Number(i.pending_amount):0)}),{expected:0,applied:0,pending:0,overdue:0});
  const disabled=saving||refreshing||loading||!!loadError||!!mode;
  return <section className={styles.detail} aria-label="Ficha individual del alumno">
    <div className={styles.toolbar}><button type="button" className="secondary compact" onClick={onBack} disabled={saving||!!mode}>← Volver a mis alumnos</button><button type="button" className="secondary compact" onClick={reloadAll} disabled={saving||refreshing||loading||!!mode}>Actualizar ficha</button></div>
    {notice&&<p className="success-message" role="status">{notice}</p>}
    {warning&&<p className="error" role="alert">{warning}</p>}
    <section className="card">
      <div className={styles.heading}><div className="student-avatar" aria-hidden="true">{student.student_name.trim().slice(0,1).toUpperCase()}</div><div className={styles.headingText}><span className="eyebrow">FICHA DEL ALUMNO</span><h2>{student.student_name}</h2><p className="muted">{student.school||'Colegio no indicado'}</p><span className={`payment-badge ${student.student_active?'paid':''}`}>{student.student_active?'Activo':'Inactivo'}</span></div><button className="secondary compact" type="button" disabled={disabled} onClick={()=>start('edit')}>Editar datos</button></div>
      <div className={styles.profile}><div><span>Responsable de pago</span><strong>{student.customer_name}</strong><span>{student.customer_whatsapp}</span></div><div><span>Mensualidad de referencia</span><strong>{student.monthly_fee===null?'Sin contrato':money(student.monthly_fee)}</strong>{student.contract_id&&student.starts_on&&student.ends_on&&<span>Vence día {student.due_day} · {month(student.starts_on)} a {month(student.ends_on)}</span>}</div></div>
      <div className={styles.actions}><button className="secondary" type="button" disabled={saving||refreshing||!!mode} onClick={()=>onGoToParents(student.student_id)}>Tarjeta digital / Padres</button>{canAdjust&&<button className="secondary" type="button" disabled={disabled} onClick={()=>start('adjust')}>Ajustar cuotas futuras</button>}{isOwner&&student.student_active&&<button type="button" className="secondary void-link" disabled={disabled} onClick={()=>start('deactivate')}>Dar de baja</button>}</div>
      {!student.student_active&&<p className="note">Alumno inactivo. Las cuotas conservadas y los pagos históricos siguen disponibles. La reactivación todavía no está habilitada.</p>}
    </section>
    {mode&&<section ref={formRef} className={`card student-form ${styles.editCard}`}><span className="eyebrow">GESTIÓN DEL ALUMNO</span><h2>{mode==='edit'?'Editar datos':mode==='adjust'?'Ajustar cuotas futuras':'Dar de baja al alumno'}</h2>
      <form onSubmit={save}><fieldset disabled={saving||refreshing}>
        {mode==='edit'?<><div className="form-grid"><div><label htmlFor="detail-name">Nombre y apellido</label><input id="detail-name" required minLength={2} maxLength={120} value={form.name} onChange={e=>set('name',e.target.value)} /></div><div><label htmlFor="detail-school">Colegio (opcional)</label><input id="detail-school" maxLength={160} value={form.school} onChange={e=>set('school',e.target.value)} /></div><div><label htmlFor="detail-guardian">Responsable de pago</label><input id="detail-guardian" required minLength={2} maxLength={120} value={form.guardian} onChange={e=>set('guardian',e.target.value)} /></div><div><label htmlFor="detail-phone">WhatsApp</label><input id="detail-phone" required type="tel" maxLength={30} value={form.phone} onChange={e=>set('phone',e.target.value)} /></div></div>{guardianChanged&&<label className={styles.confirm}><input type="checkbox" checked={form.confirmed} onChange={e=>set('confirmed',e.target.checked)}/><span>Confirmo el cambio de responsable o teléfono. Los accesos anteriores de este alumno se revocarán; será necesaria una nueva invitación. No afecta a otros alumnos.</span></label>}</>:mode==='adjust'?<><p className="muted">Se modificarán las cuotas de este contrato desde el mes seleccionado hasta su finalización. El mes actual y las cuotas anteriores no se tocan. Las cuotas con movimientos (incluso anulados) o revisiones pendientes se omiten.</p><div className="form-grid"><div><label htmlFor="detail-from">Desde qué mes</label><input id="detail-from" type="month" required min={firstFuture(student)} max={student.ends_on?.slice(0,7)} value={form.from} onChange={e=>set('from',e.target.value)}/></div><div><label htmlFor="detail-fee">Nueva mensualidad (Gs.)</label><input id="detail-fee" required type="number" inputMode="numeric" min={1} max={100000000} step={1} value={form.fee} onChange={e=>set('fee',e.target.value)}/></div><div><label htmlFor="detail-due">Día de vencimiento</label><select id="detail-due" value={form.due} onChange={e=>set('due',e.target.value)}>{Array.from({length:28},(_,i)=><option key={i+1} value={i+1}>Día {i+1}</option>)}</select></div></div><label className={styles.confirm}><input type="checkbox" checked={form.confirmed} onChange={e=>set('confirmed',e.target.checked)}/><span>Confirmo el nuevo importe y vencimiento para las cuotas futuras elegibles.</span></label></>:<><p className="muted">El alumno quedará inactivo desde ahora. Se cancelarán sus cuotas a partir del mes futuro elegido, incluso si pertenecen a otro año. Las cuotas anteriores y su historial se conservan. Si existen pagos vigentes o solicitudes pendientes en las cuotas a cancelar, la baja será rechazada.</p><label htmlFor="detail-cancel-from">Primer mes a cancelar</label><input id="detail-cancel-from" required type="month" min={nextMonth()} max="2100-12" value={form.from} onChange={e=>set('from',e.target.value)}/><label htmlFor="detail-reason">Motivo de baja</label><input id="detail-reason" required minLength={3} maxLength={200} value={form.reason} onChange={e=>set('reason',e.target.value)} placeholder="Ej.: finalización del servicio"/><label className={styles.confirm}><input type="checkbox" checked={form.confirmed} onChange={e=>set('confirmed',e.target.checked)}/><span>Confirmo la baja. Entiendo que las cuotas canceladas ya no se podrán cobrar y que todavía no se puede reactivar al alumno desde la aplicación.</span></label></>}
      </fieldset>{error&&<p className="error" role="alert">{error}</p>}<div className="form-actions"><button type="button" className="secondary" disabled={saving} onClick={close}>Cancelar</button><button type="submit" className={mode==='deactivate'?'danger-button':'primary'} disabled={!allowed||saving||refreshing||loading||!!loadError}>{saving?'Guardando…':mode==='deactivate'?'Confirmar baja':mode==='adjust'?'Aplicar cambios':'Guardar datos'}</button></div></form>
    </section>}
    <section className="card"><div className="section-heading"><div><h2>Tarjeta anual del alumno</h2><p className="muted">Seleccioná un mes para consultar su detalle.</p></div><div className={styles.year}><label htmlFor="detail-year">Año</label><select id="detail-year" value={year} disabled={saving||!!mode} onChange={e=>{setLoading(true);setYear(Number(e.target.value));setExpanded(null);}}>{Array.from({length:81},(_,i)=>2020+i).map(y=><option key={y} value={y}>{y}</option>)}</select></div></div>
      {loading?<p className="muted" role="status">Consultando mensualidades…</p>:loadError?<><p className="error" role="alert">{loadError}</p><button className="secondary" onClick={()=>{setLoading(true);setReload(n=>n+1);}}>Reintentar</button></>:currentRows.length===0?<p className="muted">No hay mensualidades para este año.</p>:<>
        <div className={styles.summary}><div><span>Saldo vencido del año</span><strong className={totals.overdue?'pending':'paid-text'}>{money(totals.overdue)}</strong></div><div><span>Pagado</span><strong className="paid-text">{money(totals.applied)}</strong></div><div><span>Saldo restante del año</span><strong>{money(totals.pending)}</strong><small>Incluye cuotas futuras.</small></div></div>
        <div className={styles.months}>{currentRows.map(i=>{const [label,kind]=status(i),open=expanded===i.installment_id,cancelled=i.payment_status==='cancelled';return <article className={`${styles.monthCard} ${kind==='paid'?styles.paid:kind==='overdue'?styles.overdue:''}`} key={i.installment_id}><button type="button" className={styles.monthButton} aria-expanded={open} onClick={()=>setExpanded(open?null:i.installment_id)}><strong>{month(i.period)}</strong><span className={`payment-badge ${kind}`}>{label}</span><span className={styles.amount}>{cancelled?'Sin saldo':i.pending_amount===0?'Saldo: '+money(0):'Pendiente: '+money(i.pending_amount)}</span><small>{open?'Ocultar detalle ↑':'Ver detalle ↓'}</small></button>{open&&<div className={styles.monthDetail}><dl className="parent-amounts"><div><dt>Vencimiento</dt><dd>{date(i.due_on)}</dd></div><div><dt>{cancelled?'Importe original':'Cuota'}</dt><dd>{money(i.expected_amount)}</dd></div><div><dt>Aplicado</dt><dd>{money(i.applied_amount)}</dd></div><div><dt>Saldo pendiente</dt><dd>{money(i.pending_amount)}</dd></div></dl><p className="muted">{i.payment_count} movimiento(s), incluidos anulados.{i.pending_review?' Tiene una solicitud de revisión pendiente.':''}</p>{!cancelled&&<button className="secondary compact" type="button" disabled={saving||refreshing||!!mode} onClick={()=>onGoToPayments({studentId:student.student_id,installmentId:i.installment_id,period:i.period.slice(0,7),autoOpen:i.pending_amount>0})}>{i.pending_amount>0?'Registrar pago de este mes':'Ver cobros de este mes'}</button>}</div>}</article>;})}</div>
        <p className="note">Las cuotas canceladas conservan el importe original como referencia, pero no forman parte del saldo. Cada mensualidad conserva su propio importe, aunque cambie el contrato.</p>
      </>}
    </section>
  </section>;
}
