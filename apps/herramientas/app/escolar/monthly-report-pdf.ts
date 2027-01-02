// Entrega 17C-B. Small, deterministic PDF 1.4 renderer for this report only.
// No remote fonts, HTML, scripts, third-party service or npm dependencies.
import { REGULAR_WIDTHS, BOLD_WIDTHS } from './monthly-report-font';
import { reportMoney, reportDate, reportMonthLabel, reportTimestamp, reportMethodLabel, reportStatusLabel, type MonthlyReport } from './monthly-report';

const W=595.28,H=841.89,M=36,R=W-M,CONTENT=W-M*2,BOTTOM=797;
const C={navy:'#173153',blue:'#245ee7',ink:'#23344a',muted:'#53677e',line:'#dbe3ee',soft:'#f3f6fa',white:'#ffffff',green:'#166534',paleGreen:'#edf7ef',amber:'#945600',paleAmber:'#fff5e6',red:'#a12546',paleBlue:'#eef4ff'};
const special='\u20ac\u0081\u201a\u0192\u201e\u2026\u2020\u2021\u02c6\u2030\u0160\u2039\u0152\u008d\u017d\u008f\u0090\u2018\u2019\u201c\u201d\u2022\u2013\u2014\u02dc\u2122\u0161\u203a\u0153\u009d\u017e\u0178';
function byte(c:string):number|undefined {const n=c.codePointAt(0)!;if(n===0x131)return 127;if((n>=32&&n<=126)||(n>=160&&n<=255))return n;const i=special.indexOf(c);return i>=0&&n>=256?128+i:undefined;}
const clusters=(s:string)=>s.match(/\P{M}\p{M}*|\p{M}+/gu)??[];
// Preserve standard Spanish/Latin characters and the extra tilded Latin
// letters used in Guarani names. Unknown symbols are explicitly escaped.
function tilded(c:string):string|null {const m=/^([A-Za-z])\u0303$/u.exec(c.normalize('NFD'));return m?m[1]:null;}
function printable(s:string):string {
  return clusters(s.normalize('NFC').replace(/\s+/gu,' ').trim()).map(c=>{
    if((Array.from(c).length===1&&byte(c)!==undefined)||tilded(c))return c;
    return Array.from(c).map(ch=>byte(ch)!==undefined?ch:`[U+${ch.codePointAt(0)!.toString(16).toUpperCase().padStart(4,'0')}]`).join('');
  }).join('');
}
const hexText=(s:string)=>Array.from(s).map(c=>{const b=byte(c);if(b===undefined)throw new Error('PDF encoding');return b.toString(16).padStart(2,'0');}).join('');
const utf16Hex=(s:string)=>'feff'+s.split('').map(c=>c.charCodeAt(0).toString(16).padStart(4,'0')).join('');
type Glyph={base:string;tilde:boolean};
function glyphs(s:string):Glyph[]{return clusters(s).map(c=>{if(Array.from(c).length===1&&byte(c)!==undefined)return {base:c,tilde:false};const b=tilded(c);if(b)return {base:b==='i'?'\u0131':b,tilde:true};throw new Error('PDF encoding');});}
function glyphWidth(c:string,size:number,bold=false){const widths=bold?BOLD_WIDTHS:REGULAR_WIDTHS;const b=c==='\u0131'?105:byte(c)??63;return (widths[b-32]??1000)*size/1000;}
function width(s:string,size:number,bold=false){return glyphs(s).reduce((a,g)=>a+glyphWidth(g.base,size,bold),0);}
function wrap(raw:string,max:number,size:number,bold=false):string[]{
  const s=printable(raw);if(!s)return [''];const lines:string[]=[];let line='';
  for(const word of s.split(' ')){
    if(width(word,size,bold)>max){
      if(line){lines.push(line);line='';}
      for(const c of clusters(word)){if(line&&width(line+c,size,bold)>max){lines.push(line);line='';}line+=c;}
    }else{const next=line?line+' '+word:word;if(line&&width(next,size,bold)>max){lines.push(line);line=word;}else line=next;}
  }
  if(line)lines.push(line);return lines;
}
const num=(x:number)=>x.toFixed(3).replace(/\.?0+$/,'')||'0';
const rgb=(hex:string)=>[1,3,5].map(i=>num(parseInt(hex.slice(i,i+2),16)/255)).join(' ');
const gs=(n:number)=>'Gs. '+reportMoney(n);
const cap=(s:string)=>s.charAt(0).toUpperCase()+s.slice(1);

type Cell={text:string;align?:'left'|'right'|'center';bold?:boolean;color?:string};
type Column={label:string;width:number;align?:'left'|'right'|'center'};
const cell=(text:string,align:Cell['align']='left',bold=false,color=C.ink):Cell=>({text,align,bold,color});
class ReportLayout{
  pages:string[][]=[]; y=0;
  constructor(private report:MonthlyReport){this.newPage();}
  get page(){return this.pages[this.pages.length-1];}
  text(raw:string,x:number,y:number,size=10,bold=false,color=C.ink,align:Cell['align']='left'){
    const s=printable(raw),tw=width(s,size,bold);const left=align==='right'?x-tw:align==='center'?x-tw/2:x;
    const gs=glyphs(s),hasTilde=gs.some(g=>g.tilde),base=gs.map(g=>g.base).join('');
    if(hasTilde)this.page.push(`/Span << /ActualText <${utf16Hex(s)}> >> BDC`);
    this.page.push(`BT /${bold?'F2':'F1'} ${num(size)} Tf ${rgb(color)} rg 1 0 0 1 ${num(left)} ${num(H-y)} Tm <${hexText(base)}> Tj ET`);
    if(hasTilde){
      let at=left;
      for(const g of gs){const gw=glyphWidth(g.base,size,bold);if(g.tilde){
        const middle=at+gw/2,half=Math.min(size*.21,gw*.53),amp=size*.045;
        const cy=H-y+size*(/^[A-Z]$/.test(g.base)?.81:.65);
        this.page.push(`${rgb(color)} RG ${num(size*(bold?.064:.046))} w ${num(middle-half)} ${num(cy)} m ${num(middle-half*.55)} ${num(cy+amp*2)} ${num(middle-half*.25)} ${num(cy+amp)} ${num(middle)} ${num(cy)} c ${num(middle+half*.25)} ${num(cy-amp)} ${num(middle+half*.55)} ${num(cy-amp*2)} ${num(middle+half)} ${num(cy)} c S`);
      }at+=gw;}
      this.page.push('EMC');
    }
  }
  rect(x:number,y:number,w:number,h:number,fill:string){this.page.push(`${rgb(fill)} rg ${num(x)} ${num(H-y-h)} ${num(w)} ${num(h)} re f`);}
  line(x1:number,y1:number,x2:number,y2:number,color=C.line){this.page.push(`${rgb(color)} RG 0.6 w ${num(x1)} ${num(H-y1)} m ${num(x2)} ${num(H-y2)} l S`);}
  newPage(){
    this.pages.push([]);
    this.rect(M,27,30,29,C.blue);this.text('Gs.',M+15,46,12,true,C.white,'center');
    this.text('CuantoEs Escolar',M+40,39,17,true,C.navy);this.text('Control digital de mensualidades',M+40,52,8.5,false,C.muted);
    this.text('RESUMEN MENSUAL',R,37,9,true,C.blue,'right');this.text(cap(reportMonthLabel(this.report.period)),R,52,10,true,C.navy,'right');
    this.line(M,66,R,66,C.blue);
    let y=82;for(const line of wrap(this.report.business_name,CONTENT,12,true)){this.text(line,M,y,12,true,C.navy);y+=15;}
    this.text('Generado: '+reportTimestamp(this.report.generated_at)+' (Paraguay)',M,y,9,false,C.muted);this.y=y+17;
  }
  ensure(h:number){if(this.y+h>BOTTOM)this.newPage();}
  heading(s:string,detail?:string){
    const lines=detail?wrap(detail,CONTENT,9):[];this.ensure(25+lines.length*12+35);this.text(s,M,this.y+12,12,true,C.navy);this.y+=20;
    for(const l of lines){this.text(l,M,this.y+8,9,false,C.muted);this.y+=12;}this.y+=4;
  }
  paragraph(s:string,size=9,color=C.muted){for(const line of wrap(s,CONTENT,size)){this.ensure(size+5);this.text(line,M,this.y+size,size,false,color);this.y+=size+4;}this.y+=5;}
  metrics(items:{label:string;value:string;fill:string;color:string}[]){
    const gap=8,w=(CONTENT-(items.length-1)*gap)/items.length;
    const lines=items.map(i=>wrap(i.label,w-18,9));const valueSizes=items.map(i=>Math.max(9,Math.min(16,(w-18)*16/Math.max(width(printable(i.value),16,true),1))));
    const h=Math.max(...lines.map(l=>l.length))*11+35;this.ensure(h+9);
    items.forEach((i,j)=>{const x=M+j*(w+gap);this.rect(x,this.y,w,h,i.fill);lines[j].forEach((l,k)=>this.text(l,x+9,this.y+13+k*11,9,false,C.muted));this.text(i.value,x+9,this.y+h-12,valueSizes[j],true,i.color);});this.y+=h+9;
  }
  pairs(rows:[string,string][][]){
    const gap=20,w=(CONTENT-gap)/2;const heights=rows.map(pair=>Math.max(...pair.map(([l,v])=>Math.max(wrap(l,w-8-width(printable(v),10,true),9).length,1)))*12+7);
    for(let i=0;i<rows.length;i++){this.ensure(heights[i]);rows[i].forEach(([l,v],j)=>{const x=M+j*(w+gap);const valWidth=width(printable(v),10,true);const lines=wrap(l,Math.max(65,w-10-valWidth),9);lines.forEach((s,k)=>this.text(s,x,this.y+10+k*12,9,false,C.muted));this.text(v,x+w,this.y+10,10,true,C.ink,'right');this.line(x,this.y+heights[i]-2,x+w,this.y+heights[i]-2);});this.y+=heights[i];}this.y+=8;
  }
  table(title:string,columns:Column[],rows:Cell[][],empty:string){
    const size=8.6,lh=11,pad=5;const colTotal=columns.reduce((a,c)=>a+c.width,0);if(colTotal>CONTENT+0.01)throw new Error('PDF column width');
    const header=()=>{
      const lines=columns.map(c=>wrap(c.label,c.width-2*pad,8.3,true));const h=Math.max(...lines.map(a=>a.length))*10+10;
      this.rect(M,this.y,colTotal,h,C.navy);let x=M;
      columns.forEach((c,i)=>{const align=c.align??'left';lines[i].forEach((s,k)=>this.text(s,align==='right'?x+c.width-pad:align==='center'?x+c.width/2:x+pad,this.y+12+k*10,8.3,true,C.white,align));x+=c.width;});this.y+=h;
    };
    const start=(continued=false)=>{this.ensure(76);this.text(title+(continued?' (continuaci\u00f3n)':''),M,this.y+12,12,true,C.navy);this.y+=20;header();};
    if(!rows.length){this.ensure(40);this.text(title,M,this.y+12,12,true,C.navy);this.y+=20;this.paragraph(empty,9);this.y+=4;return;}
    const firstHeight=Math.max(...rows[0].map((c,i)=>wrap(c.text,columns[i].width-2*pad,size,c.bold).length))*lh+2*pad;
    this.ensure(Math.min(320,firstHeight+60));start();
    rows.forEach((row,index)=>{
      if(row.length!==columns.length)throw new Error('PDF row width');
      const lines=row.map((c,i)=>wrap(c.text,columns[i].width-2*pad,size,c.bold));
      const count=Math.max(...lines.map(l=>l.length));const fullHeight=count*lh+2*pad;
      if(this.y+fullHeight>BOTTOM){this.newPage();start(true);}
      let offset=0;
      while(offset<count){
        let capacity=Math.floor((BOTTOM-this.y-2*pad)/lh);
        if(capacity<1){this.newPage();start(true);capacity=Math.floor((BOTTOM-this.y-2*pad)/lh);}
        if(capacity<1)throw new Error('PDF page too small');
        const take=Math.min(capacity,count-offset),h=take*lh+2*pad;
        if(index%2===0)this.rect(M,this.y,colTotal,h,C.soft);
        let x=M;
        row.forEach((c,i)=>{const align=c.align??columns[i].align??'left';lines[i].slice(offset,offset+take).forEach((s,k)=>this.text(s,align==='right'?x+columns[i].width-pad:align==='center'?x+columns[i].width/2:x+pad,this.y+pad+size+k*lh,size,c.bold??false,c.color??C.ink,align));x+=columns[i].width;});
        this.y+=h;this.line(M,this.y,M+colTotal,this.y);offset+=take;
        if(offset<count){this.newPage();start(true);}
      }
    });this.y+=13;
  }
  finish():Uint8Array{
    const current=this.pages;
    current.forEach((page,i)=>{
      const lineY=812;page.push(`${rgb(C.blue)} RG 0.6 w ${num(M)} ${num(H-lineY)} m ${num(R)} ${num(H-lineY)} l S`);
      const footer=(s:string,x:number,alignRight=false)=>{const left=alignRight?x-width(s,8):x;page.push(`BT /F1 8 Tf ${rgb(C.muted)} rg 1 0 0 1 ${num(left)} ${num(H-826)} Tm <${hexText(s)}> Tj ET`);};
      footer('Privado | Documento informativo. No es factura fiscal.',M);footer(`P\u00e1gina ${i+1} de ${current.length}`,R,true);
    });
    // ASCII-only streams and byte offsets; data is hex-encoded, never PDF operators.
    const objects:string[]=['<< /Type /Catalog /Pages 2 0 R >>','', '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding << /Type /Encoding /BaseEncoding /WinAnsiEncoding /Differences [127 /dotlessi] >> >>','<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding << /Type /Encoding /BaseEncoding /WinAnsiEncoding /Differences [127 /dotlessi] >> >>'];
    const kids:number[]=[];
    for(const ops of current){const pageId=objects.length+1,streamId=pageId+1;const stream=ops.join('\n')+'\n';kids.push(pageId);objects.push(`<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ${W} ${H}] /Resources << /Font << /F1 3 0 R /F2 4 0 R >> >> /Contents ${streamId} 0 R >>`,`<< /Length ${stream.length} >>\nstream\n${stream}endstream`);}
    objects[1]=`<< /Type /Pages /Count ${kids.length} /Kids [${kids.map(n=>`${n} 0 R`).join(' ')}] >>`;
    const infoId=objects.length+1;objects.push('<< /Title (CuantoEs Escolar - Resumen mensual) /Creator (CuantoEs Escolar) >>');
    let pos=9;const chunks=['%PDF-1.4\n'];const offsets=[0];
    objects.forEach((s,i)=>{const chunk=`${i+1} 0 obj\n${s}\nendobj\n`;offsets.push(pos);chunks.push(chunk);pos+=chunk.length;});
    const xref=pos;chunks.push(`xref\n0 ${offsets.length}\n0000000000 65535 f \n${offsets.slice(1).map(n=>`${String(n).padStart(10,'0')} 00000 n \n`).join('')}trailer\n<< /Size ${offsets.length} /Root 1 0 R /Info ${infoId} 0 R >>\nstartxref\n${xref}\n%%EOF\n`);
    return new TextEncoder().encode(chunks.join(''));
  }
}

export function makeMonthlyReportPdf(r:MonthlyReport):Uint8Array{
  const d=new ReportLayout(r),q=r.quota_summary,m=r.movement_summary;
  d.heading('1. Mensualidades del per\u00edodo','Saldos actualizados al '+reportDate(r.as_of_date)+'. Incluyen pagos aplicados antes o despu\u00e9s del mes seleccionado.');
  d.metrics([{label:'Cuotas exigibles',value:gs(q.expected_amount),fill:C.paleBlue,color:C.navy},{label:'Pagos aplicados',value:gs(q.applied_amount),fill:C.paleGreen,color:C.green},{label:'Saldo pendiente',value:gs(q.pending_amount),fill:C.paleAmber,color:C.amber}]);
  const pct=q.expected_amount?q.applied_amount/q.expected_amount:0;
  d.ensure(30);d.text('Porcentaje cubierto: '+(q.expected_amount?new Intl.NumberFormat('es-PY',{style:'percent',maximumFractionDigits:1}).format(pct):'Sin cuotas exigibles'),M,d.y+10,9,true,C.navy);d.y+=15;
  d.rect(M,d.y,CONTENT,5,C.line);if(pct>0)d.rect(M,d.y,CONTENT*Math.min(1,pct),5,C.green);d.y+=13;
  d.pairs([
    [['Alumnos con cuotas no canceladas',reportMoney(q.students_with_dues)],['Cuotas pagadas',reportMoney(q.paid_count)]],
    [['Cuotas parciales',reportMoney(q.partial_count)],['Cuotas sin pago aplicado',reportMoney(q.unpaid_count)]],
    [['Cuotas canceladas',reportMoney(q.cancelled_count)],['Importe nominal cancelado',gs(q.cancelled_nominal_amount)]],
    [['Cuotas vencidas con saldo',reportMoney(q.overdue_count)],['Saldo vencido',gs(q.overdue_amount)]],
    [['Saldo a vencer o vence hoy',gs(q.not_overdue_amount)],['Revisiones pendientes de cuotas',reportMoney(q.pending_review_count)]]
  ]);
  d.heading('2. Pagos registrados durante el mes','Incluye pagos de cuotas de otros meses. La fecha de registro no necesariamente coincide con la fecha bancaria.');
  d.metrics([{label:'Registrado bruto',value:gs(m.registered_gross_amount),fill:C.paleBlue,color:C.navy},{label:'Registrado vigente',value:gs(m.registered_valid_amount),fill:C.paleGreen,color:C.green},{label:'Registrado y anulado',value:gs(m.registered_voided_amount),fill:C.soft,color:C.red}]);
  d.pairs([[['Pagos registrados',reportMoney(m.registered_count)],['Pagos registrados vigentes',reportMoney(m.registered_valid_count)]],[['Anulaciones realizadas en el mes',reportMoney(m.voided_in_period_count)],['Importe anulado en el mes',gs(m.voided_in_period_amount)]],[['Anulados ligados a cuotas del mes',reportMoney(m.linked_voided_count)],['Cuotas del per\u00edodo (total)',reportMoney(q.quota_count)]]]);
  d.paragraph('Las anulaciones efectuadas en el mes son un indicador independiente: no se restan de nuevo del registrado vigente. Este informe no representa un cierre hist\u00f3rico inmutable ni una certificaci\u00f3n bancaria.');
  const methods=r.methods.slice().sort((a,b)=>['cash','transfer','qr','other'].indexOf(a.method)-['cash','transfer','qr','other'].indexOf(b.method));
  d.table('Medios de pago registrados en el mes',[
    {label:'Medio',width:119},{label:'Mov.',width:50,align:'right'},{label:'Bruto (Gs.)',width:118,align:'right'},{label:'Anulado (Gs.)',width:118,align:'right'},{label:'Vigente (Gs.)',width:118,align:'right'}
  ],[...methods.map(x=>[cell(reportMethodLabel[x.method]),cell(reportMoney(x.registered_count),'right'),cell(reportMoney(x.gross_amount),'right'),cell(reportMoney(x.voided_amount),'right'),cell(reportMoney(x.valid_amount),'right',true,C.green)]),[cell('TOTAL','left',true),cell(reportMoney(m.registered_count),'right',true),cell(reportMoney(m.registered_gross_amount),'right',true),cell(reportMoney(m.registered_voided_amount),'right',true),cell(reportMoney(m.registered_valid_amount),'right',true,C.green)]],'Sin movimientos.');
  if(!r.installments.length&&!r.payments.length){
    d.paragraph('3. Detalle de mensualidades: no hay cuotas para el per\u00edodo.',9,C.ink);
    d.paragraph('4. Movimientos: no hay registros, anulaciones ni aplicaciones relacionadas.',9,C.ink);
    d.paragraph('Informe privado. Sin movimientos ni cuotas registrados para el per\u00edodo consultado.');
    if(clusters(r.business_name.normalize('NFC').replace(/\s+/gu,' ')).some(c=>!(Array.from(c).length===1&&byte(c)!==undefined)&&!tilded(c)))d.paragraph('Caracteres no compatibles con la fuente latina se identifican por su c\u00f3digo Unicode [U+XXXX].');
    return d.finish();
  }
  d.table('3. Detalle de mensualidades',[
    {label:'Alumno',width:143},{label:'Vence',width:61},{label:'Cuota (Gs.)',width:80,align:'right'},{label:'Abonado (Gs.)',width:80,align:'right'},{label:'Saldo (Gs.)',width:80,align:'right'},{label:'Estado',width:79}
  ],r.installments.map(i=>[
    cell(i.student_name,'left',true),cell(reportDate(i.due_on)),cell(reportMoney(i.nominal_amount),'right'),cell(reportMoney(i.applied_amount),'right'),cell(reportMoney(i.pending_amount),'right',true,i.pending_amount?C.amber:C.green),cell(reportStatusLabel[i.status]+(i.overdue?' / vencida':'')+(i.pending_reviews?` / ${i.pending_reviews} rev.`:''),'left',false,i.overdue?C.red:i.status==='paid'?C.green:C.ink)
  ]),'No hay mensualidades para este per\u00edodo.');
  if(r.installments.length)d.paragraph('Las cuotas canceladas conservan su importe nominal en el detalle, pero no forman parte del total exigible. Una cuota parcial tambi\u00e9n puede estar vencida.');
  // One payment can be related to more than one quota. Its amount appears once;
  // subsequent allocation rows are marked as continuation of the same payment.
  const rows:Cell[][]=[];
  r.payments.forEach((p,i)=>{
    const scope=[p.registered_in_period?'Registro en mes':'',p.voided_in_period?'Anulaci\u00f3n en mes':'',p.applies_to_period?'Cuota del mes':''].filter(Boolean).join(' / ');
    p.allocations.forEach((a,j)=>{
      rows.push([cell(j===0?`#${i+1} ${reportTimestamp(p.received_at)}`:`#${i+1} (cont.)`),cell(`${a.student_name} / ${a.period.slice(0,7)} / ${gs(a.amount)}${p.voided_at?' (anulada)':''}`),cell(j===0?reportMethodLabel[p.method]:'', 'left'),cell(j===0?reportMoney(p.amount):'','right',true,p.voided_at?C.red:C.ink),cell(j===0?(p.voided_at?`Anulado ${reportTimestamp(p.voided_at)}`:'Vigente')+' / '+scope:'Continuaci\u00f3n','left',false,p.voided_at?C.red:C.ink)]);
    });
  });
  if(rows.length)d.ensure(155);
  d.heading('4. Movimientos y aplicaciones','Pagos registrados o anulados en el mes, o vinculados a sus cuotas. Cada pago se numera una sola vez; no sumar esta tabla como ingresos del mes.');
  d.table('Detalle de movimientos relacionados',[
    {label:'Nro. / registro',width:95},{label:'Alumno / cuota / aplicado',width:174},{label:'Medio',width:65},{label:'Pago (Gs.)',width:76,align:'right'},{label:'Estado / alcance',width:113}
  ],rows,'No hay movimientos relacionados con el mes.');
  d.paragraph('El reporte contiene informaci\u00f3n privada. Compartilo solamente con una persona autorizada. CuantoEs no procesa ni certifica transferencias. La fecha y los saldos corresponden a la consulta indicada en el encabezado.');
  if([r.business_name,...r.installments.map(i=>i.student_name),...r.payments.flatMap(p=>p.allocations.map(a=>a.student_name))].some(s=>clusters(s.normalize('NFC').replace(/\s+/gu,' ')).some(c=>!(Array.from(c).length===1&&byte(c)!==undefined)&&!tilded(c))))d.paragraph('Algunos caracteres no compatibles con la fuente latina se identifican por su c\u00f3digo Unicode [U+XXXX]; los datos originales permanecen intactos en CuantoEs.');
  return d.finish();
}
