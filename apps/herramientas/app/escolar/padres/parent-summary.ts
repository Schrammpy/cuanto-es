// Presentation only: use the amounts returned by the existing private-card RPC.
export type SummaryInstallment = {
  due_on: string;
  pending_amount: number;
  applied_amount: number;
  payment_status: string;
};

export function paraguayToday(now = new Date()): string {
  const parts = new Intl.DateTimeFormat('en-CA', {
    timeZone: 'America/Asuncion', year: 'numeric', month: '2-digit', day: '2-digit',
  }).formatToParts(now);
  const part = (kind: string) => parts.find(p => p.type === kind)?.value ?? '';
  return `${part('year')}-${part('month')}-${part('day')}`;
}

export function summarizeInstallments(items: readonly SummaryInstallment[], today: string) {
  let overdue = 0, overdueCount = 0, remaining = 0, applied = 0, nextAmount = 0;
  let nextDate: string | null = null;
  for (const item of items) {
    // Applied amounts are net of voided payments according to the existing RPC.
    applied += item.applied_amount;
    if (item.payment_status === 'cancelled' || item.pending_amount <= 0) continue;
    remaining += item.pending_amount;
    const due = item.due_on.slice(0, 10);
    if (due < today) {
      overdue += item.pending_amount;
      overdueCount++;
    } else if (nextDate === null || due < nextDate) {
      nextDate = due;
      nextAmount = item.pending_amount;
    } else if (due === nextDate) {
      nextAmount += item.pending_amount;
    }
  }
  return { overdue, overdueCount, remaining, applied, nextDate, nextAmount };
}

export function installmentDisplay(item: SummaryInstallment, today: string): { css: string; label: string } {
  if (item.payment_status === 'cancelled') return { css: 'cancelled', label: 'Cancelada' };
  if (item.payment_status === 'paid') return { css: 'paid', label: 'Pagado' };
  const due = item.due_on.slice(0, 10);
  if (item.pending_amount > 0 && due < today) {
    return { css: 'overdue', label: item.applied_amount > 0 ? 'Pago parcial vencido' : 'Vencido' };
  }
  if (item.pending_amount > 0 && due === today) {
    return { css: 'partial', label: item.applied_amount > 0 ? 'Pago parcial · Vence hoy' : 'Vence hoy' };
  }
  if (item.applied_amount > 0 && item.pending_amount > 0) return { css: 'partial', label: 'Pago parcial' };
  if (item.pending_amount > 0) return { css: 'pending', label: 'Por vencer' };
  return { css: item.payment_status, label: 'Sin saldo' };
}
