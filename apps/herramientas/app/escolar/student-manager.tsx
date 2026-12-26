'use client';

import { useEffect, useRef, useState, type FormEvent } from 'react';
import { getBrowserClient } from '@/lib/supabase';
import StudentDetail from './student-detail';
import type { PaymentTarget } from './school-navigation';

export type Student = {
  student_id: string; student_name: string; school: string | null; student_active: boolean;
  customer_id: string; customer_name: string; customer_whatsapp: string;
  contract_id: string | null; starts_on: string | null; ends_on: string | null;
  monthly_fee: number | null; due_day: number | null; installment_count: number;
};
type Draft = { name: string; school: string; guardian: string; phone: string; fee: string; due: string; start: string; end: string };
type Props = { businessId: string; period: string; active: boolean; isOwner: boolean; onCreated: () => void; onGoToPayments: (target: PaymentTarget) => void; onGoToParents: (studentId: string) => void };
const money = (n: number) => `Gs. ${new Intl.NumberFormat('es-PY', { maximumFractionDigits: 0 }).format(n)}`;
const monthValid = (m: string) => /^(20[2-9]\d|2100)-(0[1-9]|1[0-2])$/.test(m);
function monthsBetween(start: string, end: string) {
  if (!monthValid(start) || !monthValid(end)) return 0;
  const [sy, sm] = start.split('-').map(Number);
  const [ey, em] = end.split('-').map(Number);
  return (ey - sy) * 12 + em - sm + 1;
}
function monthLabel(date: string | null) {
  return date && monthValid(date.slice(0, 7))
    ? new Intl.DateTimeFormat('es-PY', { month: 'short', year: 'numeric', timeZone: 'UTC' }).format(new Date(`${date.slice(0, 7)}-01T12:00:00Z`)) : '—';
}
function initialDraft(period: string): Draft {
  const year = monthValid(period) ? period.slice(0, 4) : '2027';
  return { name: '', school: '', guardian: '', phone: '', fee: '', due: '5', start: `${year}-02`, end: `${year}-11` };
}
function validPhone(phone: string) {
  return /^(09\d{8}|9\d{8}|5959\d{8})$/.test(phone.replace(/[\s()+.\-]/g, ''));
}
function searchable(s: string) { return s.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase(); }

export default function StudentManager({ businessId, period, active: visibleTab, isOwner, onCreated, onGoToPayments, onGoToParents }: Props) {
  const [students, setStudents] = useState<Student[] | null>(null);
  const [selectedId, setSelectedId] = useState<string | null>(null);
  const [listBusy, setListBusy] = useState(true);
  const [listError, setListError] = useState('');
  const [reload, setReload] = useState(0);
  const [search, setSearch] = useState('');
  const [draft, setDraft] = useState<Draft>(() => initialDraft(period));
  const [open, setOpen] = useState(false);
  const [saving, setSaving] = useState(false);
  const [uncertain, setUncertain] = useState(false);
  const [formError, setFormError] = useState('');
  const [notice, setNotice] = useState('');
  const requestId = useRef<string | null>(null);
  const submitting = useRef(false);
  const alive = useRef(true);
  useEffect(() => { alive.current = true; return () => { alive.current = false; }; }, []);

  useEffect(() => {
    if (!visibleTab) return;
    let active = true;
    setListBusy(true);
    async function load() {
      try {
        const { data, error } = await getBrowserClient().rpc('cuantoes_escolar_list_students', { p_business_id: businessId });
        if (!active) return;
        if (error) { setListError(`No pudimos consultar tus alumnos (${error.code || 'API'}).`); setStudents(null); }
        else { setListError(''); setStudents((data ?? []) as Student[]); }
      } catch { if (active) { setListError('No se pudo conectar. Revisá tu conexión.'); setStudents(null); } }
      finally { if (active) setListBusy(false); }
    }
    void load();
    return () => { active = false; };
  }, [businessId, reload, visibleTab]);

  const refresh = () => { setListError(''); setListBusy(true); setReload(n => n + 1); };
  const set = (key: keyof Draft, value: string) => setDraft(prev => ({ ...prev, [key]: value }));
  function startForm() {
    setDraft(initialDraft(period)); setFormError(''); setNotice(''); setUncertain(false); requestId.current = null; setOpen(true);
  }
  function cancelForm() {
    if (submitting.current) return;
    if (uncertain && !window.confirm('El registro pudo haberse guardado. Antes de crear otra ficha, comprobá el listado de alumnos. ¿Cerrar este formulario?')) return;
    setOpen(false); setUncertain(false); setFormError(''); setDraft(initialDraft(period)); requestId.current = null;
    if (uncertain) refresh();
  }
  useEffect(() => {
    if (!saving && !uncertain) return;
    const warn = (event: BeforeUnloadEvent) => { event.preventDefault(); event.returnValue = ''; };
    window.addEventListener('beforeunload', warn);
    return () => window.removeEventListener('beforeunload', warn);
  }, [saving, uncertain]);
  const count = monthsBetween(draft.start, draft.end);
  const fee = Number(draft.fee);
  const feeOk = Number.isSafeInteger(fee) && fee >= 1 && fee <= 100000000;
  const periodOk = count >= 1 && count <= 12;
  const due = Number(draft.due);
  async function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (submitting.current) return;
    if (draft.name.trim().length < 2 || draft.guardian.trim().length < 2 || !validPhone(draft.phone) || !feeOk || !periodOk || !Number.isInteger(due) || due < 1 || due > 28) {
      setFormError('Revisá los nombres, el número de celular, el importe, el vencimiento y las fechas. El período debe tener de 1 a 12 meses.'); return;
    }
    submitting.current = true; setSaving(true); setFormError(''); setNotice('');
    try {
      requestId.current ??= crypto.randomUUID();
      const { data, error } = await getBrowserClient().rpc('cuantoes_escolar_create_student', {
        p_business_id: businessId, p_student_name: draft.name.trim(), p_school: draft.school.trim() || null,
        p_customer_name: draft.guardian.trim(), p_whatsapp: draft.phone.trim(), p_monthly_fee: fee,
        p_due_day: due, p_start_period: `${draft.start}-01`, p_end_period: `${draft.end}-01`, p_request_id: requestId.current,
      });
      if (!alive.current) return;
      if (error) {
        if (error.code === '22023' || error.code === '42501') {
          // These are explicit validation/authorization errors from PostgreSQL.
          // Keep the same request id; a failed transaction did not create rows.
          setFormError(error.code === '42501' ? 'Tu cuenta no tiene permiso para registrar alumnos en este transporte.' : 'Los datos no pasaron la validación del servidor. Revisá los campos.');
        } else {
          setUncertain(true);
          setFormError(`No pudimos confirmar el registro (${error.code || 'API'}). Reintentá el mismo envío. No crees otra ficha hasta verificar si se guardó.`);
        }
        return;
      }
      if (typeof data !== 'string' || !data) {
        setUncertain(true); setFormError('No se recibió la confirmación del registro. Reintentá el mismo envío.'); return;
      }
      setNotice(`${draft.name.trim()} fue registrado correctamente. Se generaron ${count} ${count === 1 ? 'cuota' : 'cuotas'}.`);
      setOpen(false); setUncertain(false); requestId.current = null; setDraft(initialDraft(period)); setSearch('');
      refresh(); onCreated();
    } catch {
      if (alive.current) { setUncertain(true); setFormError('No pudimos confirmar el registro. Revisá tu conexión y reintentá el mismo envío; no abras otra ficha para este alumno.'); }
    } finally {
      submitting.current = false; if (alive.current) setSaving(false);
    }
  }
  const query = searchable(search.trim());
  const digits = query.replace(/[^0-9]/g, '');
  const phoneQuery = /^[+0-9 ().-]+$/.test(query) && digits.length >= 3 ? digits.replace(/^0(?=9)/, '') : '';
  const visible = (students ?? []).filter(s => searchable(`${s.student_name} ${s.customer_name} ${s.school ?? ''} ${s.customer_whatsapp}`).includes(query) || (phoneQuery && s.customer_whatsapp.replace(/[^0-9]/g, '').includes(phoneQuery)));

  const selected = students?.find(s => s.student_id === selectedId);
  if (selectedId) {
    if (!selected) return <section className="card"><button className="secondary" onClick={()=>setSelectedId(null)}>← Volver a mis alumnos</button>{listError?<p className="error" role="alert">{listError}</p>:<p className="muted">{listBusy?'Consultando ficha…':'Alumno no disponible.'}</p>}</section>;
    return <StudentDetail key={selected.student_id} businessId={businessId} student={selected} initialYear={Number(period.slice(0,4))} active={visibleTab} isOwner={isOwner} refreshing={listBusy} onBack={()=>setSelectedId(null)} onChanged={()=>{refresh();onCreated();}} onGoToPayments={onGoToPayments} onGoToParents={onGoToParents}/>;
  }

  return <section className="student-section" aria-label="Gestión de alumnos">
    <div className="section-heading"><div><h2>Mis alumnos</h2><p className="muted">Administrá tus alumnos y sus mensualidades.</p></div><button className="primary" onClick={startForm} disabled={open}>+ Agregar alumno</button></div>
    {notice && <p className="success-message" role="status">{notice}</p>}
    {open && <section className="card student-form"><div className="section-heading"><div><span className="eyebrow">NUEVA FICHA</span><h2>Registrar alumno</h2><p className="muted">Completá los datos del servicio contratado.</p></div></div>
      <form onSubmit={save}>
        <fieldset disabled={saving || uncertain}>
          <legend>Datos del alumno</legend>
          <div className="form-grid"><div><label htmlFor="student-name">Nombre y apellido *</label><input id="student-name" value={draft.name} onChange={e => set('name', e.target.value)} required minLength={2} maxLength={120} autoComplete="off" placeholder="Nombre del alumno" /></div>
          <div><label htmlFor="student-school">Colegio (opcional)</label><input id="student-school" value={draft.school} onChange={e => set('school', e.target.value)} maxLength={160} autoComplete="off" placeholder="Nombre del colegio" /></div></div>
        </fieldset>
        <fieldset disabled={saving || uncertain}>
          <legend>Responsable de pago</legend>
          <div className="form-grid"><div><label htmlFor="student-guardian">Nombre y apellido *</label><input id="student-guardian" value={draft.guardian} onChange={e => set('guardian', e.target.value)} required minLength={2} maxLength={120} autoComplete="off" placeholder="Padre, madre o tutor" /></div>
          <div><label htmlFor="student-phone">WhatsApp *</label><input id="student-phone" type="tel" inputMode="tel" autoComplete="off" value={draft.phone} onChange={e => set('phone', e.target.value)} required maxLength={30} placeholder="0981 000 000" /><small className="muted">Número paraguayo, con o sin +595.</small></div></div>
        </fieldset>
        <fieldset disabled={saving || uncertain}>
          <legend>Mensualidades del servicio</legend>
          <div className="form-grid"><div><label htmlFor="student-fee">Mensualidad (Gs.) *</label><input id="student-fee" type="number" inputMode="numeric" min={1} max={100000000} step={1} required value={draft.fee} onChange={e => set('fee', e.target.value)} placeholder="300000" /></div>
          <div><label htmlFor="student-due">Día de vencimiento *</label><select id="student-due" value={draft.due} onChange={e => set('due', e.target.value)}>{Array.from({length:28}, (_, i) => <option key={i+1} value={i+1}>Día {i+1} de cada mes</option>)}</select></div>
          <div><label htmlFor="student-start">Primer mes *</label><input id="student-start" type="month" required min="2020-01" max="2100-12" value={draft.start} onChange={e => set('start', e.target.value)} /></div>
          <div><label htmlFor="student-end">Último mes *</label><input id="student-end" type="month" required min={draft.start || '2020-01'} max="2100-12" value={draft.end} onChange={e => set('end', e.target.value)} /></div></div>
        </fieldset>
        <div className="installment-preview" aria-live="polite"><span className="eyebrow">GENERACIÓN AUTOMÁTICA DE CUOTAS</span>{periodOk && feeOk ? <><strong>{count} {count === 1 ? 'mensualidad' : 'mensualidades'} de {money(fee)}</strong><span>Total del contrato: <b>{money(count * fee)}</b></span></> : <span>Ingresá un importe y un período de 1 a 12 meses para calcular las cuotas.</span>}</div>
        {formError && <p className="error" role="alert">{formError}</p>}
        {uncertain && <p className="note">Los datos se mantienen sin cambios para que el reintento no duplique el registro. No recargues la página ni cierres sesión hasta confirmar el resultado.</p>}
        <div className="form-actions"><button type="button" className="secondary" disabled={saving} onClick={cancelForm}>{uncertain ? 'Cerrar y verificar listado' : 'Cancelar'}</button><button className="primary" type="submit" disabled={saving || !periodOk || !feeOk}>{saving ? 'Guardando…' : uncertain ? 'Reintentar registro' : 'Guardar alumno'}</button></div>
      </form>
    </section>}
    <section className="card student-list"><div className="section-heading"><div><h2>Alumnos registrados</h2><p className="muted">{students ? `${students.filter(s => s.student_active).length} activos · ${students.length} registrados` : 'Consultá tus registros'}</p></div><button className="secondary compact" onClick={refresh} disabled={listBusy}>Actualizar</button></div>
      {listError ? <p role="alert" className="error">{listError}</p> : (students === null || listBusy) ? <p role="status" className="muted">Consultando alumnos…</p> : students.length === 0 ? <div className="empty-students"><strong>Todavía no tenés alumnos registrados.</strong><p className="muted">Agregá tu primer alumno para generar sus mensualidades automáticamente.</p>{!open && <button className="secondary" onClick={startForm}>Registrar primer alumno</button>}</div> : <>
        <label htmlFor="student-search">Buscar alumno o responsable</label><input id="student-search" type="search" value={search} onChange={e => setSearch(e.target.value)} placeholder="Nombre, colegio o WhatsApp" autoComplete="off" />
        {students.length >= 1000 && <p className="note">El listado puede estar limitado a 1.000 registros por la API. La búsqueda se aplica a los registros cargados.</p>}
        {visible.length === 0 ? <p className="muted search-empty">No encontramos alumnos con esa búsqueda.</p> : <div className="student-rows">{visible.map(s => <article className="student-row" key={s.student_id}>
          <div className="student-main"><div className="student-avatar" aria-hidden="true">{s.student_name.trim().slice(0,1).toUpperCase()}</div><div className="student-info"><strong>{s.student_name}</strong><span>{s.school || 'Colegio no indicado'}</span><span className={s.student_active ? 'student-status active' : 'student-status'}>{s.student_active ? 'Activo' : 'Inactivo'}</span></div></div>
          <div className="student-contact"><span className="student-meta">Responsable</span><strong>{s.customer_name}</strong><span>{s.customer_whatsapp}</span></div>
          <div className="student-contract"><span className="student-meta">Mensualidad de referencia</span><strong>{s.monthly_fee === null ? 'Sin contrato' : money(s.monthly_fee)}</strong>{s.contract_id && <><span>{monthLabel(s.starts_on)} – {monthLabel(s.ends_on)}</span><span>{s.installment_count} cuotas · vence día {s.due_day}</span></>}</div>
          <div style={{gridColumn:'1 / -1',display:'flex',justifyContent:'flex-end'}}><button type="button" className="secondary compact" style={{width:'100%'}} disabled={open||saving||listBusy} onClick={()=>{setNotice('');setSelectedId(s.student_id);}}>Ver ficha</button></div>
        </article>)}</div>}
      </>}
    </section>
  </section>;
}
