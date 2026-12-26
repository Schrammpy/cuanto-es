// Manual WhatsApp messages. No tokens, private links, writes or external API calls.
type Contact = {
  student_name: string; customer_name: string; customer_whatsapp: string;
  period: string; due_on: string; pending_amount: number;
};
type Movement = {
  period: string; applied_amount: number; received_at: string; voided_at: string | null;
};
export type WhatsAppDraft = { title: string; recipient: string; phone: string; message: string; url: string };
const money = (n: number) => `Gs. ${new Intl.NumberFormat('es-PY', { maximumFractionDigits: 0 }).format(n)}`;
const month = (p: string) => new Intl.DateTimeFormat('es-PY', { month:'long', year:'numeric', timeZone:'UTC' }).format(new Date(`${p.slice(0,7)}-01T12:00:00Z`));
const date = (p: string) => `${p.slice(8,10)}/${p.slice(5,7)}/${p.slice(0,4)}`;
const dayPY = (now: Date) => {
  const parts = new Intl.DateTimeFormat('en-CA', { timeZone:'America/Asuncion', year:'numeric', month:'2-digit', day:'2-digit' }).formatToParts(now);
  const value = (type: string) => parts.find(part => part.type === type)?.value ?? '';
  return `${value('year')}-${value('month')}-${value('day')}`;
};
export function whatsappPhone(value: string): string | null {
  // Database stores normalized Paraguayan mobile numbers. Never infer a recipient.
  const phone = value.trim();
  return /^\+?5959\d{8}$/.test(phone) ? phone.replace(/^\+/, '') : null;
}
function makeDraft(contact: Contact, title: string, message: string): WhatsAppDraft | null {
  const phone = whatsappPhone(contact.customer_whatsapp);
  if (!phone) return null;
  return { title, recipient: contact.customer_name, phone: `+${phone}`, message, url: `https://wa.me/${phone}?text=${encodeURIComponent(message)}` };
}
export function reminderDraft(contact: Contact, business: string, now = new Date()): WhatsAppDraft | null {
  if (!Number.isSafeInteger(contact.pending_amount) || contact.pending_amount <= 0) return null;
  const due = contact.due_on.slice(0,10);
  const today = dayPY(now);
  const overdue = due < today;
  const title = overdue ? 'Recordatorio de cuota vencida' : due === today ? 'Recordatorio de vencimiento de hoy' : 'Recordatorio de vencimiento';
  const when = overdue ? `venció el ${date(due)}` : due === today ? `vence hoy, ${date(due)}` : `vence el ${date(due)}`;
  return makeDraft(contact, title, `Hola, ${contact.customer_name}. Te saluda ${business}.\n\nTe recordamos que la mensualidad de transporte escolar de ${contact.student_name}, correspondiente a ${month(contact.period)}, ${when}.\nSaldo pendiente: ${money(contact.pending_amount)}.\n\nSi ya realizaste el pago, por favor avisanos. Muchas gracias.\nMensaje preparado con CuantoEs Escolar.`);
}
export function confirmationDraft(contact: Contact, movement: Movement, business: string): WhatsAppDraft | null {
  if (movement.voided_at !== null || !Number.isSafeInteger(movement.applied_amount) || movement.applied_amount <= 0 || contact.period !== movement.period) return null;
  const registered = dayPY(new Date(movement.received_at));
  // Confirm only the actual allocation, not the full installment or an effective payment date.
  return makeDraft(contact, 'Confirmación de pago registrado', `Hola, ${contact.customer_name}. Te saluda ${business}.\n\nRegistramos un pago de ${money(movement.applied_amount)} correspondiente al transporte escolar de ${contact.student_name} de ${month(movement.period)}.\nFecha de registro: ${date(registered)}.\n\nMuchas gracias.\nMensaje preparado con CuantoEs Escolar.`);
}
