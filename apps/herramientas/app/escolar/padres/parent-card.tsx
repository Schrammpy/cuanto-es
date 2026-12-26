'use client';
import { useEffect, useRef, useState, type FormEvent } from 'react';
import { paraguayToday, summarizeInstallments, installmentDisplay } from './parent-summary';
import ParentBusinessProfile from './parent-business-profile';
import styles from './parent-card.module.css';
import { reasons, type Reason, type Review, money, month, date, time, methodLabel, statusLabel } from '../parent-shared';

type Installment = { installment_id: string; period: string; due_on: string; expected_amount: number; applied_amount: number; pending_amount: number; payment_status: string; payments: {amount:number;method:string;received_at:string;voided_at:string|null}[]; reviews: Review[] };
type Card = { business_name: string; student_name: string; year: number; installments: Installment[]; business_profile?: unknown };
type Draft = { installment: string; reason: Reason; amount: string; note: string; requestId: string };
class ApiError extends Error { constructor(message:string,public status:number){super(message);} }
async function api<T>(body: Record<string,unknown>): Promise<T> {
  const res = await fetch('/api/escolar/padres',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(body),credentials:'same-origin',cache:'no-store'});
  const data = await res.json();
  if (!res.ok) throw new ApiError(data.error || 'No pudimos completar la consulta.',res.status);
  return data as T;
}
export default function ParentCard(){
  const [invitation,setInvitation]=useState(''); const [ready,setReady]=useState(false);
  const [year,setYear]=useState(2027); const [card,setCard]=useState<Card|null>(null);
  const [busy,setBusy]=useState(false); const [loading,setLoading]=useState(true); const [error,setError]=useState(''); const [notice,setNotice]=useState('');
  const [draft,setDraft]=useState<Draft|null>(null); const [uncertain,setUncertain]=useState(false);
  const running=useRef(false); const version=useRef(0);
  // A single open installment keeps the annual card compact without hiding its history.
  const [selectedId,setSelectedId]=useState<string|null>(null);
  const detailHeading=useRef<HTMLHeadingElement>(null);
  useEffect(()=>{
    if(!selectedId || !detailHeading.current)return;
    detailHeading.current.focus({preventScroll:true});
    detailHeading.current.scrollIntoView({block:'nearest'});
  },[selectedId]);
  function selectInstallment(id:string){
    if(busy||draft)return;
    setSelectedId(current=>current===id?null:id);
  }
  function closeDetail(){
    if(busy||draft)return;
    if(selectedId){
      const tile=document.getElementById(`month-${selectedId}`);
      tile?.focus({preventScroll:true});
      tile?.scrollIntoView({block:'nearest'});
    }
    setSelectedId(null);
  }
  async function load(y:number){
    const v=++version.current; setLoading(true); setError(''); setCard(null);
    try { const data=await api<Card>({action:'card',year:y}); if(v===version.current)setCard(data); }
    catch(e){ if(v===version.current)setError(e instanceof ApiError?e.message:'No se pudo consultar la tarjeta. Reintentá.'); }
    finally { if(v===version.current)setLoading(false); }
  }
  useEffect(()=>{ const hash=window.location.hash.slice(1); if(hash){setInvitation(hash);setLoading(false);} else {void load(2027);} setReady(true); return ()=>{version.current++;}; },[]);
  async function activate(){
    if(running.current)return; running.current=true;setBusy(true);setError('');
    try { await api({action:'prepare',invitation}); await api({action:'activate',invitation}); window.history.replaceState(null,'',window.location.pathname);setInvitation('');await load(year); }
    catch(e){setError(e instanceof ApiError?e.message:'No pudimos confirmar el acceso. Reintentá desde este mismo navegador.');}
    finally{running.current=false;setBusy(false);}
  }
  async function logout(){ if(running.current)return;running.current=true;setBusy(true);try{await api({action:'logout'});version.current++;setCard(null);setDraft(null);setSelectedId(null);setNotice('');setError('Cerraste el acceso en este navegador. Pedí una nueva invitación para volver a ingresar.');}catch{setError('No se pudo cerrar el acceso. Reintentá.');}finally{running.current=false;setBusy(false);} }
  function open(i:Installment){setDraft({installment:i.installment_id,reason:i.pending_amount>0?'missing_payment':'incorrect_amount',amount:String(i.pending_amount||i.applied_amount),note:'',requestId:crypto.randomUUID()});setUncertain(false);setError('');setNotice('');}
  async function submit(e:FormEvent){ e.preventDefault(); if(!draft||running.current)return;
    const monetary=draft.reason==='missing_payment'||draft.reason==='incorrect_amount';const amount=monetary?Number(draft.amount):null;
    if(monetary&&(draft.amount.trim()===''||!Number.isSafeInteger(amount)||Number(amount)<(draft.reason==='missing_payment'?1:0)||Number(amount)>100000000)){setError('Ingresá un importe válido en guaraníes.');return;}
    if(!monetary&&draft.note.trim().length<3){setError('Contanos brevemente qué debemos revisar.');return;}
    running.current=true;setBusy(true);setError('');setNotice('');
    try{await api({action:'review',installment:draft.installment,reason:draft.reason,amount,note:draft.note,requestId:draft.requestId});setDraft(null);setUncertain(false);setNotice('Solicitud enviada. Tu transportista deberá revisar la información.');await load(year);}
    catch(e){setUncertain(!(e instanceof ApiError)||e.status>=500);setError(e instanceof ApiError?e.message:'No se pudo confirmar la solicitud. Reintentá el mismo envío.');}
    finally{running.current=false;setBusy(false);}
  }
  const today=paraguayToday();
  const summary=summarizeInstallments(card?.installments??[],today);
  const selected=card?.installments.find(item=>item.installment_id===selectedId);
  return <div className="shell"><header className="top"><div className="top-inner"><div className="brand"><span className="brand-icon">Gs.</span><span>Cuanto<strong>Es</strong><small>Escolar · Familias</small></span></div>{card&&<button className="secondary compact" onClick={logout} disabled={busy}>Cerrar acceso</button>}</div></header><main className="dashboard parent-dashboard">
  {!ready?<p role="status">Iniciando…</p>:invitation?<section className="card"><span className="eyebrow">INVITACIÓN PRIVADA</span><h1>Tu tarjeta digital</h1><p>Activá el acceso que te compartió tu transportista. No necesitás crear una cuenta.</p><p className="note">Usá tu propio celular. Si ya tenías otra tarjeta en este navegador, este acceso la reemplazará.</p><button className="primary full" disabled={busy} onClick={activate}>{busy?'Activando…':'Activar mi tarjeta'}</button>{error&&<p className="error" role="alert">{error}</p>}</section>:<>
  {notice&&<p className="success-message" role="status">{notice}</p>}{error&&<p className="error" role="alert">{error}</p>}
  {loading?<p role="status">Consultando tu tarjeta…</p>:!card?<section className="card"><h1>Mi tarjeta digital</h1><p>Si todavía no tenés acceso, pedile una invitación privada a tu transportista.</p><button className="secondary" onClick={()=>void load(year)}>Volver a consultar</button></section>:<>
  <div className="title-row"><div><span className="eyebrow">MI TARJETA DIGITAL</span><h1>{card.student_name}</h1><p className="muted">{card.business_name}</p></div><div className="parent-year"><label htmlFor="card-year">Año</label><select id="card-year" value={year} disabled={busy||!!draft} onChange={e=>{const y=Number(e.target.value);setYear(y);setSelectedId(null);setNotice('');void load(y);}}>{Array.from({length:81},(_,i)=>2020+i).map(y=><option key={y}>{y}</option>)}</select></div></div>
  <section className="hero" aria-label="Resumen de cuotas vencidas"><div className="hero-label">Saldo vencido de {year}</div><div className="hero-amount">{money(summary.overdue)}</div><small>{!card.installments.length?'No hay cuotas registradas para este año.':summary.overdueCount===0?'No tenés cuotas vencidas de este año.':`${summary.overdueCount} ${summary.overdueCount===1?'cuota vencida':'cuotas vencidas'} con saldo pendiente.`} No incluye cuotas que todavía no vencieron.</small></section>
  <div className="stats" aria-label="Resumen de mensualidades">
    <section className="card stat"><span>Próximo vencimiento</span><strong>{summary.nextDate?money(summary.nextAmount):'Sin cuotas por vencer'}</strong>{summary.nextDate&&<small className="muted">{summary.nextDate===today?'Vence hoy · ':''}{date(summary.nextDate)}</small>}</section>
    <section className="card stat"><span>Pagos aplicados a cuotas de {year}</span><strong className="paid-text">{money(summary.applied)}</strong></section>
    <section className="card stat"><span>Saldo restante del año</span><strong>{money(summary.remaining)}</strong><small className="muted">Incluye cuotas futuras.</small></section>
  </div>
  <section className={`card ${styles.annual}`} aria-labelledby="annual-title">
    <div className={styles.heading}>
      <div><span className="eyebrow">TARJETA ESCOLAR {year}</span><h2 id="annual-title">Mis mensualidades</h2></div>
      <button className="secondary compact" disabled={busy||!!draft} onClick={()=>void load(year)}>Actualizar</button>
    </div>
    <p className={styles.hint}>Tocá un mes para ver sus pagos, vencimiento y solicitudes.</p>
    {!card.installments.length?<p className={styles.empty}>No hay cuotas registradas para este año.</p>:
      <div className={styles.grid}>
        {card.installments.map(i=>{
          const display=installmentDisplay(i,today);
          const isSelected=selected?.installment_id===i.installment_id;
          const paid=i.payment_status==='paid';
          const cancelled=i.payment_status==='cancelled';
          const pendingReview=i.reviews.some(r=>r.status==='pending');
          return <button type="button" id={`month-${i.installment_id}`} key={i.installment_id}
            className={`${styles.month} ${styles[display.css]??''} ${isSelected?styles.selected:''}`}
            aria-expanded={isSelected} aria-controls={isSelected?'selected-month-detail':undefined}
            disabled={busy||!!draft} onClick={()=>selectInstallment(i.installment_id)}>
            <span className={styles.monthName}>{month(i.period).replace(/\s+de\s+\d{4}$/,'')}</span>
            <span className={`payment-badge ${display.css} ${styles.badge}`}>{display.label}</span>
            {!cancelled&&<span className={styles.amount}><small>{paid?'Abonado':'Saldo'}</small><strong>{money(paid?i.applied_amount:i.pending_amount)}</strong></span>}
            {cancelled&&<span className={styles.cancelText}>Sin cobro pendiente</span>}
            {pendingReview&&<span className={styles.reviewFlag}>En revisión</span>}
            <span className={styles.monthAction}>{isSelected?'Ocultar detalle ↑':'Ver detalle ↓'}</span>
          </button>;
        })}
      </div>}
  </section>
  {selected&&(()=>{const i=selected; const display=installmentDisplay(i,today);return <article key={i.installment_id} className={`card parent-month ${styles.detail}`} id="selected-month-detail" aria-labelledby="selected-month-title">
    <div className={styles.heading}>
      <div><span className="eyebrow">DETALLE DE MENSUALIDAD</span><h2 id="selected-month-title" ref={detailHeading} tabIndex={-1}>{month(i.period)}</h2></div>
      <button type="button" className="secondary compact" disabled={busy||!!draft} onClick={closeDetail}>Cerrar detalle</button>
    </div>
    <p className={styles.detailStatus}><span className={`payment-badge ${display.css}`}>{display.label}</span> <span className="muted">Vence: {date(i.due_on)}</span></p>
    <dl className="parent-amounts"><div><dt>Cuota</dt><dd>{money(i.expected_amount)}</dd></div><div><dt>Pago registrado</dt><dd>{money(i.applied_amount)}</dd></div><div><dt>Saldo pendiente</dt><dd className={i.pending_amount>0?'pending':'paid-text'}>{money(i.pending_amount)}</dd></div></dl>
  {!i.payments.length&&<p className="note">Todavía no hay pagos registrados para esta mensualidad.</p>}
  {!!i.payments.length&&<details open><summary>Ver pagos ({i.payments.length})</summary>{i.payments.map((p,n)=><div className="parent-detail" key={n}><strong className={p.voided_at?'voided-amount':'paid-text'}>{money(p.amount)}</strong><small>{methodLabel(p.method)} · {time(p.received_at)}{p.voided_at?' · Anulado':''}</small></div>)}</details>}
  {!!i.reviews.length&&<details open={i.reviews.some(r=>r.status==='pending')||undefined}><summary>Solicitudes ({i.reviews.length})</summary>{i.reviews.map(r=><div className="parent-detail" key={r.review_id}><strong>{reasons[r.reason]}</strong><small>{statusLabel(r.status)} · {time(r.created_at)}</small>{r.reported_amount!==null&&<span>Importe informado: {money(r.reported_amount)}</span>}{r.note&&<span>{r.note}</span>}{r.response&&<span><b>Respuesta:</b> {r.response}</span>}</div>)}</details>}
  {!i.reviews.some(r=>r.status==='pending')&&<button className="secondary full" disabled={busy||!!draft} onClick={()=>open(i)}>Solicitar revisión</button>}
  {draft?.installment===i.installment_id&&<form className="review-form" onSubmit={submit}><h3>Solicitar revisión</h3><label htmlFor="review-reason">Motivo</label><select id="review-reason" disabled={busy||uncertain} value={draft.reason} onChange={e=>setDraft({...draft,reason:e.target.value as Reason})}>{Object.entries(reasons).map(([v,l])=><option value={v} key={v}>{l}</option>)}</select>{(draft.reason==='missing_payment'||draft.reason==='incorrect_amount')&&<><label htmlFor="review-amount">{draft.reason==='missing_payment'?'Importe del pago que falta':'Importe correcto que abonaste'} (Gs.)</label><input id="review-amount" type="number" min={draft.reason==='missing_payment'?1:0} max={100000000} step={1} required value={draft.amount} disabled={busy||uncertain} onChange={e=>setDraft({...draft,amount:e.target.value})}/></>}<label htmlFor="review-note">Comentario {draft.reason==='other'||draft.reason==='wrong_payment'?'(obligatorio)':'(opcional)'}</label><textarea id="review-note" maxLength={500} rows={3} value={draft.note} disabled={busy||uncertain} onChange={e=>setDraft({...draft,note:e.target.value})}/><p className="note">La solicitud no cambia tu saldo hasta que el transportista verifique el pago.</p>{error&&<p className="error" role="alert">{error}</p>}<div className="form-actions"><button type="button" className="secondary" disabled={busy} onClick={()=>{setDraft(null);setUncertain(false);setError('');void load(year);}}> {uncertain?'Cerrar y verificar':'Cancelar'}</button><button className="primary" disabled={busy}>{busy?'Enviando…':uncertain?'Reintentar envío':'Enviar solicitud'}</button></div></form>}
  </article>;})()}
  <ParentBusinessProfile profile={card.business_profile} />
  </> }</> }
  </main><footer>CuantoEs.com.py · Paraguay · Tarjeta privada</footer></div>;
}
