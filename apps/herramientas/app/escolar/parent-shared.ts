export const reasons = { missing_payment: 'Ya pagué y no figura', incorrect_amount: 'El importe registrado es incorrecto', wrong_payment: 'Hay un pago registrado por error', other: 'Otra consulta sobre la cuota' } as const;
export type Reason = keyof typeof reasons;
export const money = (n: number) => `Gs. ${new Intl.NumberFormat('es-PY', { maximumFractionDigits: 0 }).format(n)}`;
export const month = (d: string) => new Intl.DateTimeFormat('es-PY', { month: 'long', year: 'numeric', timeZone: 'UTC' }).format(new Date(`${d.slice(0,7)}-01T12:00:00Z`));
export const date = (d: string) => d.slice(0,10).split('-').reverse().join('/');
export const time = (d: string) => new Intl.DateTimeFormat('es-PY', { dateStyle: 'short', timeStyle: 'short', timeZone: 'America/Asuncion' }).format(new Date(d));
export const methodLabel = (m: string) => ({cash:'Efectivo',transfer:'Transferencia',qr:'QR',other:'Otro'} as Record<string,string>)[m] ?? 'Otro';
export const statusLabel = (s: string) => ({pending:'Pendiente de revisión',resolved:'Atendida',not_verified:'No verificada'} as Record<string,string>)[s] ?? s;
export type Review = { review_id: string; reason: Reason; reported_amount: number | null; note: string; status: 'pending'|'resolved'|'not_verified'; created_at: string; response: string | null; resolved_at: string | null };
