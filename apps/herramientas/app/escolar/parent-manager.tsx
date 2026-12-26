'use client';
import { useEffect, useRef, useState, type FormEvent } from 'react';
import { getBrowserClient } from '@/lib/supabase';
import { reasons, type Review, money, month, time, statusLabel } from './parent-shared';
import type { PaymentTarget, ParentFocus } from './school-navigation';

type Student = {student_id:string;student_name:string;student_active:boolean;customer_name:string;customer_whatsapp:string};
type Access = {pending_invitation:boolean;active_sessions:number;next_session_expiry:string|null};
type Invite = {studentId:string;url:string;expires:string;reset?:boolean};
type Inbox = Review & {student_id:string;student_name:string;customer_name:string;installment_id:string;period:string};
type Props = {businessId:string;onGoToPayments:(target:PaymentTarget)=>void;active:boolean;focus:ParentFocus|null;onFocusHandled:(id:number)=>void};
export default function ParentManager({businessId,onGoToPayments,active,focus,onFocusHandled}:Props){
 const [students,setStudents]=useState<Student[]>([]);const [selected,setSelected]=useState('');const [access,setAccess]=useState<Access|null>(null);const [invite,setInvite]=useState<Invite|null>(null);
 const [reviews,setReviews]=useState<Inbox[]>([]);const [filter,setFilter]=useState('pending');const [reload,setReload]=useState(0);const [statusReload,setStatusReload]=useState(0);
 const [loading,setLoading]=useState(true);const [reviewsLoading,setReviewsLoading]=useState(true);const [accessLoading,setAccessLoading]=useState(false);const [studentsError,setStudentsError]=useState('');const [reviewError,setReviewError]=useState('');const [accessError,setAccessError]=useState('');const [notice,setNotice]=useState('');
 const [resetError,setResetError]=useState('');
 const [busy,setBusy]=useState(false);const [reviewId,setReviewId]=useState('');const [response,setResponse]=useState('');const [resolution,setResolution]=useState<'resolved'|'not_verified'>('resolved');const [uncertain,setUncertain]=useState(false);
 const lock=useRef(false); const alive=useRef(true);
 const focusId=focus?.id??null;
 const [loadedFocusId,setLoadedFocusId]=useState<number|null>(null);
 const handledFocus=useRef<number|null>(null);
 const [navigationNotice,setNavigationNotice]=useState('');
 useEffect(()=>{alive.current=true;return()=>{alive.current=false;};},[]);
 const student=students.find(s=>s.student_id===selected);
 useEffect(()=>{if(!active)return;let live=true;setLoading(true);setStudentsError('');setLoadedFocusId(null);
 void (async()=>{try{const {data,error}=await getBrowserClient().rpc('cuantoes_escolar_list_students',{p_business_id:businessId});if(!live)return;if(error)throw error;setStudents((data??[]) as Student[]);setLoadedFocusId(focusId);}catch{if(live)setStudentsError('No pudimos consultar los alumnos. Volvé a intentar.');}finally{if(live)setLoading(false);}})();return()=>{live=false;};},[businessId,active,reload,focusId]);
 useEffect(()=>{if(!active||!selected)return;let live=true;setAccessLoading(true);setAccess(null);setAccessError('');
 void (async()=>{try{const {data,error}=await getBrowserClient().rpc('cuantoes_escolar_parent_access_status',{p_business_id:businessId,p_student_id:selected});if(!live)return;if(error||!Array.isArray(data)||!data[0])throw error??new Error();setAccess(data[0] as Access);}catch{if(live)setAccessError('No pudimos consultar los accesos. Volvé a intentar.');}finally{if(live)setAccessLoading(false);}})();return()=>{live=false;};},[businessId,selected,active,statusReload]);
 useEffect(()=>{if(!active)return;let live=true;setReviewsLoading(true);setReviewError('');
 void (async()=>{try{const {data,error}=await getBrowserClient().rpc('cuantoes_escolar_list_reviews',{p_business_id:businessId,p_status:filter});if(!live)return;if(error)throw error;setReviews((data??[]) as Inbox[]);}catch{if(live)setReviewError('No pudimos consultar las solicitudes. Volvé a intentar.');}finally{if(live)setReviewsLoading(false);}})();return()=>{live=false;};},[businessId,active,filter,reload]);
 // Preselect only a student returned by the authorized business list.
 // Never issue or revoke an invitation automatically.
 useEffect(()=>{
  if(!active||!focus||focus.handled||handledFocus.current===focus.id||loading||studentsError||loadedFocusId!==focus.id)return;
  handledFocus.current=focus.id;
  if(busy||lock.current||reviewId){setNavigationNotice('Terminá o cerrá la operación de Padres antes de seleccionar otro alumno.');}
  else if(!students.some(s=>s.student_id===focus.studentId)){setNavigationNotice('El alumno de la ficha no está disponible en el listado de este transporte.');}
  else if(selected!==focus.studentId&&invite){setNavigationNotice('Hay una invitación generada. Copiá su enlace si todavía lo necesitás y después elegí el nuevo alumno en el listado.');}
  else{
   setNavigationNotice('');
   if(selected!==focus.studentId){setSelected(focus.studentId);setInvite(null);setAccess(null);setAccessLoading(true);setNotice('');setAccessError('');setResetError('');}
  }
  onFocusHandled(focus.id);
 },[active,focus,loading,studentsError,loadedFocusId,busy,reviewId,students,selected,invite,onFocusHandled]);
 async function issue(){if(!student?.student_active||lock.current)return;if(!window.confirm(`Generar una invitación privada para ${student.student_name}? Las invitaciones anteriores sin activar quedarán invalidadas.`))return;lock.current=true;setBusy(true);setAccessError('');setResetError('');setNotice('');setInvite(null);
 try{const {data,error}=await getBrowserClient().rpc('cuantoes_escolar_issue_parent_invite',{p_business_id:businessId,p_student_id:student.student_id});if(error||!Array.isArray(data)||!data[0]||!(/^[a-f0-9]{64}$/.test(data[0].invitation_token)))throw error??new Error();if(!alive.current)return;setInvite({studentId:student.student_id,url:`${window.location.origin}/escolar/padres#${data[0].invitation_token}`,expires:data[0].expires_at});setStatusReload(n=>n+1);}
 catch{if(alive.current)setAccessError('No pudimos confirmar la invitación. Podés generar otra; la anterior sin activar quedará invalidada.');}finally{lock.current=false;if(alive.current)setBusy(false);}}
 // The verified 11A RPC revokes and issues in one database transaction.
 // Never implement reset as two independent requests or automatically retry it.
 async function resetAccess(){
  if(!active||!student?.student_active||!access||accessLoading||busy||lock.current||reviewId)return;
  const confirmed=window.confirm(`¿Restablecer el acceso familiar de ${student.student_name}?\n\nResponsable: ${student.customer_name} (${student.customer_whatsapp}).\n\nTodos los enlaces y accesos anteriores de este alumno dejarán de funcionar, incluso en otros dispositivos. Se generará una nueva invitación privada. Los pagos y las mensualidades se conservarán.\n\nConfirmá que el responsable es el correcto antes de continuar.`);
  if(!confirmed)return;
  lock.current=true;setBusy(true);setAccessError('');setResetError('');setNotice('');setInvite(null);
  try{
   const {data,error}=await getBrowserClient().rpc('cuantoes_escolar_reset_parent_access',{p_business_id:businessId,p_student_id:student.student_id});
   if(error)throw error;
   const result=Array.isArray(data)&&data.length===1?data[0]:null;
   if(!result||typeof result.invitation_token!=='string'||!(/^[a-f0-9]{64}$/.test(result.invitation_token))||typeof result.expires_at!=='string'||!Number.isFinite(Date.parse(result.expires_at)))throw new Error();
   if(!alive.current)return;
   setInvite({studentId:student.student_id,url:`${window.location.origin}/escolar/padres#${result.invitation_token}`,expires:result.expires_at,reset:true});
   setNotice('Acceso restablecido. Los enlaces y accesos anteriores de este alumno quedaron invalidados. Compartí la nueva invitación solo con el responsable autorizado.');
  }catch{
   // A lost response does not prove that the transaction failed. Refresh status;
   // keep the uncertainty message separate so the status request cannot erase it.
   if(alive.current)setResetError('No pudimos confirmar el restablecimiento. El estado se actualizará. Si no recibiste el nuevo enlace, verificá el estado y el responsable antes de volver a restablecer el acceso. No reenvíes enlaces anteriores.');
  }finally{
   lock.current=false;
   if(alive.current){setBusy(false);setStatusReload(n=>n+1);}
  }
 }
 async function revoke(){if(!student||lock.current||!window.confirm(`¿Revocar todos los accesos e invitaciones de ${student.student_name}?`))return;lock.current=true;setBusy(true);setAccessError('');setResetError('');setNotice('');setInvite(null);
 try{const {error}=await getBrowserClient().rpc('cuantoes_escolar_revoke_parent_access',{p_business_id:businessId,p_student_id:student.student_id});if(error)throw error;if(alive.current)setNotice('Accesos revocados. Podés generar una nueva invitación.');}
 catch{if(alive.current)setAccessError('No pudimos confirmar la revocación. Actualizá el estado antes de continuar.');}finally{lock.current=false;if(alive.current){setBusy(false);setStatusReload(n=>n+1);}}}
 async function copy(){if(!invite)return;try{await navigator.clipboard.writeText(invite.url);setNotice('Enlace copiado. Compartilo solamente con el responsable.');}catch{setNotice('Seleccioná y copiá manualmente el enlace privado.');}}
 async function answer(e:FormEvent){e.preventDefault();if(lock.current||!reviewId||response.trim().length<3)return;lock.current=true;setBusy(true);setReviewError('');setNotice('');
 try{const {error}=await getBrowserClient().rpc('cuantoes_escolar_resolve_review',{p_business_id:businessId,p_review_id:reviewId,p_status:resolution,p_response:response.trim()});if(error){if(error.code==='22023'||error.code==='42501'){setUncertain(false);setReviewError('No se pudo atender la solicitud. Revisá su estado o los permisos de tu cuenta.');return;}throw error;}if(alive.current){setNotice('Respuesta guardada. El responsable podrá verla en su tarjeta.');setReviewId('');setUncertain(false);setResponse('');setReload(x=>x+1);}}
 catch{if(alive.current){setUncertain(true);setReviewError('No pudimos confirmar la respuesta. Reintentá con los mismos datos o actualizá el listado.');}}finally{lock.current=false;if(alive.current)setBusy(false);}}
 const canRevoke=access&&(access.pending_invitation||Number(access.active_sessions)>0);
 const phone=student?.customer_whatsapp.replace(/[^0-9]/g,'')??'';
 const local=typeof window!=='undefined'&&['localhost','127.0.0.1'].includes(window.location.hostname);
 const wa=invite&&student&&/^5959\d{8}$/.test(phone)?`https://wa.me/${phone}?text=${encodeURIComponent(`Hola, te comparto tu tarjeta digital de transporte escolar en CuantoEs Escolar. Activá tu acceso privado desde tu celular: ${invite.url}\nEl enlace es de un solo uso. No lo compartas con otras personas.`)}`:'';
 return <section className="parent-manager"><div className="section-heading"><div><h2>Padres y tutores</h2><p className="muted">Compartí tarjetas digitales y atendé las solicitudes de las familias.</p></div><button className="secondary compact" disabled={busy||!!reviewId} onClick={()=>{setReload(n=>n+1);setStatusReload(n=>n+1);}}>Actualizar</button></div>
 {notice&&<p className="success-message" role="status">{notice}</p>}
 {navigationNotice&&<p className="note" role="status">{navigationNotice}</p>}
 <section className="card parent-access"><h2>Administrar acceso familiar</h2><p className="muted">Cada alumno tiene su propio acceso privado. El enlace de invitación vence a los 7 días.</p>{studentsError&&<p className="error" role="alert">{studentsError}</p>}
 <label htmlFor="parent-student">Alumno</label><select id="parent-student" value={selected} disabled={busy||loading} onChange={e=>{setSelected(e.target.value);setInvite(null);setAccess(null);setNotice('');setAccessError('');setResetError('');setNavigationNotice('');}}><option value="">{loading?'Consultando alumnos…':'Seleccioná un alumno'}</option>{students.map(s=><option key={s.student_id} value={s.student_id}>{s.student_name}{!s.student_active?' (inactivo)':''}</option>)}</select>
 {student&&<><p className="parent-contact"><strong>{student.customer_name}</strong><br/><span className="muted">{student.customer_whatsapp}</span></p>{accessLoading?<p className="muted">Consultando estado…</p>:access&&<div className="installment-preview"><span>Invitación sin activar: <b>{access.pending_invitation?'Sí':'No'}</b></span><span>Accesos activos: <b>{access.active_sessions}</b></span></div>}
 <div className="parent-actions"><button className="primary" disabled={busy||!student.student_active||accessLoading} onClick={issue}>Generar invitación</button><button className="secondary" disabled={busy||accessLoading||!canRevoke} onClick={revoke}>Revocar accesos</button></div>
 <p className="note">Generá una invitación para habilitar otro dispositivo sin desconectar los anteriores.</p>
 {student.student_active&&<><button type="button" className="secondary full" disabled={busy||accessLoading||!access||!!reviewId} onClick={resetAccess}>Restablecer acceso</button><p className="note">Si el responsable perdió el acceso o cambió de celular, restablecé el acceso para invalidar todos los anteriores y generar un nuevo enlace privado. No modifica los pagos ni las mensualidades.</p></>}
 </>}
 {accessError&&<p className="error" role="alert">{accessError}</p>}
 {resetError&&<p className="error" role="alert">{resetError}</p>}
 {invite&&student?.student_id===invite.studentId&&<div className="invite-result"><strong>{invite.reset?'Nuevo acceso privado generado':'Invitación privada generada'}</strong>{invite.reset&&<p>Los accesos anteriores ya no funcionan. Compartí este nuevo enlace únicamente con el responsable autorizado.</p>}<p className="muted">Válida hasta {time(invite.expires)}. Copiá el enlace ahora; no se puede recuperar después.</p><label htmlFor="private-link">Enlace para el padre o tutor</label><input id="private-link" value={invite.url} readOnly onFocus={e=>e.target.select()}/><div className="parent-actions"><button className="secondary" onClick={copy}>Copiar enlace</button>{wa&&!local&&<a className="parent-wa" href={wa} target="_blank" rel="noopener noreferrer">Enviar por WhatsApp</a>}</div>{local&&<p className="note">En desarrollo local el enlace solo sirve en tu computadora. Probalo en una ventana de incógnito. WhatsApp se habilita al publicar la aplicación.</p>}</div>}
 </section>
 <section className="card review-inbox"><div className="section-heading"><div><h2>Solicitudes de revisión</h2><p className="muted">Verificá los pagos informados y respondé a cada familia.</p></div></div><label htmlFor="review-filter">Estado</label><select id="review-filter" value={filter} disabled={busy||!!reviewId} onChange={e=>setFilter(e.target.value)}><option value="pending">Pendientes</option><option value="all">Todas</option><option value="resolved">Atendidas</option><option value="not_verified">No verificadas</option></select>
 {reviewError&&<p className="error" role="alert">{reviewError}</p>}{reviewsLoading?<p className="muted">Consultando solicitudes…</p>:reviews.length===0?<p className="note">No hay solicitudes en este estado.</p>:reviews.map(r=><article className="review-item" key={r.review_id}><div className="section-heading"><div><strong>{r.student_name}</strong><p className="muted">{r.customer_name} · {month(r.period)}</p></div><span className={`payment-badge ${r.status==='pending'?'partial':r.status==='resolved'?'paid':'voided'}`}>{statusLabel(r.status)}</span></div><strong>{reasons[r.reason]}</strong>{r.reported_amount!==null&&<p className="reported">Importe informado: {money(r.reported_amount)}</p>}<small className="muted">{time(r.created_at)}</small>{r.note&&<p className="review-note">{r.note}</p>}{r.response&&<p className="review-note"><b>Respuesta:</b> {r.response}</p>}
 {r.status==='pending'&&<div className="parent-actions"><button className="secondary compact" disabled={busy||!!reviewId} onClick={()=>onGoToPayments({studentId:r.student_id,installmentId:r.installment_id,period:r.period.slice(0,7),autoOpen:false})}>Ver cobros de esta cuota</button><button className="primary compact" disabled={busy||!!reviewId} onClick={()=>{setReviewId(r.review_id);setResponse('');setResolution('resolved');setUncertain(false);setReviewError('');}}>Responder</button></div>}
 {reviewId===r.review_id&&<form className="review-form" onSubmit={answer}><label htmlFor="resolution">Resultado</label><select id="resolution" disabled={busy||uncertain} value={resolution} onChange={e=>setResolution(e.target.value as 'resolved'|'not_verified')}><option value="resolved">Atendida</option><option value="not_verified">No se pudo verificar</option></select><label htmlFor="response">Respuesta al responsable</label><textarea id="response" minLength={3} maxLength={500} rows={3} required disabled={busy||uncertain} value={response} onChange={e=>setResponse(e.target.value)}/><p className="note">Responder no cambia el saldo. Si corresponde, registrá o anulá el pago desde Cobros antes de responder.</p><div className="form-actions"><button type="button" className="secondary" disabled={busy} onClick={()=>{setReviewId('');setUncertain(false);setReviewError('');setReload(x=>x+1);}}> {uncertain?'Cerrar y verificar':'Cancelar'}</button><button className="primary" disabled={busy||response.trim().length<3}>{busy?'Guardando…':uncertain?'Reintentar respuesta':'Guardar respuesta'}</button></div></form>}
 </article>)}{reviews.length===200&&<p className="note">Se muestran hasta 200 solicitudes por estado.</p>}</section></section>;
}
