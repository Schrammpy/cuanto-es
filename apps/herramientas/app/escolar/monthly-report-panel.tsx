'use client';

import { useEffect, useRef, useState, type FormEvent } from 'react';
import { getBrowserClient } from '@/lib/supabase';
import { currentReportMonth, validReportMonth, parseMonthlyReport, reportMonthLabel } from './monthly-report';
import styles from './monthly-report.module.css';

type Props={businessId:string;userId:string;disabled:boolean};
type ReportFile={url:string;name:string;month:string};

export default function MonthlyReportPanel({businessId,userId,disabled}:Props){
  // This month is intentionally independent from Cobros, whose initial period
  // is clamped to February 2027. The PDF defaults to the calendar month in PY.
  const [month,setMonth]=useState(()=>currentReportMonth());
  const [busy,setBusy]=useState(false);
  const [error,setError]=useState('');
  const [file,setFile]=useState<ReportFile|null>(null);
  const request=useRef<AbortController|null>(null);
  const fileUrl=useRef<string|null>(null);
  function revokeFile(){if(fileUrl.current){URL.revokeObjectURL(fileUrl.current);fileUrl.current=null;}}
  useEffect(()=>()=>{request.current?.abort();request.current=null;if(fileUrl.current){URL.revokeObjectURL(fileUrl.current);fileUrl.current=null;}},[]);
  useEffect(()=>{
    if(disabled){request.current?.abort();request.current=null;setBusy(false);if(fileUrl.current){URL.revokeObjectURL(fileUrl.current);fileUrl.current=null;}setFile(null);}
  },[disabled]);
  function changeMonth(value:string){setMonth(value);setError('');revokeFile();setFile(null);}
  async function download(e:FormEvent<HTMLFormElement>){
    e.preventDefault();
    if(disabled||request.current||!validReportMonth(month))return;
    const controller=new AbortController();request.current=controller;const current=()=>request.current===controller&&!controller.signal.aborted;
    setBusy(true);setError('');revokeFile();setFile(null);
    const timeout=window.setTimeout(()=>controller.abort(),45000);
    try{
      const sb=getBrowserClient();
      const before=await sb.auth.getSession();
      if(!current())return;
      if(before.error||before.data.session?.user.id!==userId)throw new Error('SESSION');
      const {data,error:rpcError}=await sb.rpc('cuantoes_escolar_monthly_report',{p_business_id:businessId,p_period:`${month}-01`}).abortSignal(controller.signal);
      if(!current())return;
      if(rpcError){setError(rpcError.code==='42501'?'No ten\u00e9s permiso para descargar el resumen de este transporte.': 'No pudimos consultar el resumen. Actualiz\u00e1 e intent\u00e1 nuevamente.');return;}
      const report=parseMonthlyReport(data,month);
      // Lazy load the local PDF renderer. No report data is sent elsewhere.
      const {makeMonthlyReportPdf}=await import('./monthly-report-pdf');
      if(!current())return;
      const after=await sb.auth.getSession();
      if(!current())return;
      if(after.error||after.data.session?.user.id!==userId)throw new Error('SESSION');
      const bytes=makeMonthlyReportPdf(report);
      const buffer=new ArrayBuffer(bytes.length);new Uint8Array(buffer).set(bytes);
      const url=URL.createObjectURL(new Blob([buffer],{type:'application/pdf'}));
      fileUrl.current=url;
      const name=`CuantoEs_Escolar_Resumen_${month}.pdf`;
      setFile({url,name,month});
      // If the browser blocks a programmatic download, the visible link below
      // remains available until the month/section/session changes.
      const a=document.createElement('a');a.href=url;a.download=name;a.rel='noopener';document.body.appendChild(a);
      try{a.click();}finally{a.remove();}
    }catch(err){
      if(current())setError(err instanceof Error&&err.message==='SESSION'?'Tu sesi\u00f3n cambi\u00f3. Volv\u00e9 a ingresar.':'No pudimos generar un PDF confiable. Intent\u00e1 nuevamente; si persiste, contact\u00e1 con CuantoEs.');
    }finally{
      window.clearTimeout(timeout);
      if(request.current===controller){if(controller.signal.aborted)setError('La consulta tard\u00f3 demasiado. Intent\u00e1 nuevamente.');request.current=null;setBusy(false);}
    }
  }
  return <section className={`card ${styles.panel}`} aria-label="Resumen mensual PDF">
    <div className={styles.intro}><span className="eyebrow">RESUMEN MENSUAL</span><h2>Tu reporte en PDF</h2><p className="muted">Cuotas, pagos, saldos y movimientos del mes, en un solo documento.</p></div>
    <form onSubmit={download} className={styles.form}>
      <div className={styles.month}><label htmlFor="monthly-report-month">Mes del reporte</label><input id="monthly-report-month" type="month" min="2020-01" max="2100-12" value={month} onChange={e=>changeMonth(e.target.value)} disabled={disabled||busy} required/></div>
      <button type="submit" className="primary" disabled={disabled||busy||!validReportMonth(month)}>{busy?'Preparando PDF\u2026':'Descargar resumen mensual'}</button>
    </form>
    <p className={`note ${styles.note}`}>El reporte comienza en el mes actual de Paraguay. Podés elegir otro mes. Contiene los saldos al momento de la consulta y los pagos registrados en el mes elegido.</p>
    {disabled&&<p className={`note ${styles.note}`} role="status">Terminá o cancelá la operación en curso antes de generar el PDF.</p>}
    {error&&<p className="error" role="alert">{error}</p>}
    {file&&!disabled&&<p className={`success-message ${styles.result}`} role="status">PDF de {reportMonthLabel(file.month)} preparado. <a href={file.url} download={file.name}>Volver a descargar</a>.</p>}
  </section>;
}
