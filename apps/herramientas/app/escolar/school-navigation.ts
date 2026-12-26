// CuantoEs Escolar - Entrega 08. Navigation only; no write operations.
export type PaymentTarget = {
  studentId: string;
  installmentId: string;
  period: string;
  autoOpen: boolean;
};
export type PaymentFocus = PaymentTarget & { id: number; handled: boolean };
export type ParentFocus = { studentId: string; id: number; handled: boolean };
