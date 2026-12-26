// Entrega 10B: exact JSON keys and limits from the verified 10A RPCs.
export type ProfileDetails = {
  whatsapp: string | null;
  bank_name: string | null;
  account_holder: string | null;
  account_number: string | null;
  payment_alias: string | null;
  payment_instructions: string | null;
};
export type BusinessProfile = ProfileDetails & { business_name: string };
export type ProfileDraft = { [K in keyof BusinessProfile]: string };
const detailKeys = ['whatsapp', 'bank_name', 'account_holder', 'account_number', 'payment_alias', 'payment_instructions'] as const;
export function parseProfileDetails(value: unknown): ProfileDetails | null {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return null;
  const record = value as Record<string, unknown>;
  if (detailKeys.some(key => record[key] !== null && typeof record[key] !== 'string')) return null;
  return Object.fromEntries(detailKeys.map(key => [key, record[key]])) as ProfileDetails;
}
export function parseBusinessProfile(value: unknown): BusinessProfile | null {
  const details = parseProfileDetails(value);
  if (!details) return null;
  const record = value as Record<string, unknown>;
  if (typeof record.business_name !== 'string' || !record.business_name.trim()) return null;
  return { business_name: record.business_name, ...details };
}
export function toDraft(profile: BusinessProfile): ProfileDraft {
  return { business_name: profile.business_name, whatsapp: profile.whatsapp ?? '', bank_name: profile.bank_name ?? '',
    account_holder: profile.account_holder ?? '', account_number: profile.account_number ?? '',
    payment_alias: profile.payment_alias ?? '', payment_instructions: profile.payment_instructions ?? '' };
}
export function normalizePhone(value: string): string | null {
  const phone = value.trim().replace(/[\s()+.\-]/g, '');
  if (/^09\d{8}$/.test(phone)) return '+595' + phone.slice(1);
  if (/^9\d{8}$/.test(phone)) return '+595' + phone;
  if (/^5959\d{8}$/.test(phone)) return '+' + phone;
  return null;
}
export function validateDraft(draft: ProfileDraft): { profile: BusinessProfile; error: '' } | { profile: null; error: string } {
  const text = (key: keyof ProfileDraft) => draft[key].trim();
  const business_name = text('business_name');
  const rawPhone = text('whatsapp');
  const whatsapp = rawPhone ? normalizePhone(rawPhone) : null;
  const bank_name = text('bank_name') || null;
  const account_holder = text('account_holder') || null;
  const account_number = text('account_number') || null;
  const payment_alias = text('payment_alias') || null;
  const payment_instructions = text('payment_instructions') || null;
  if (!business_name || [...business_name].length > 120) return { profile: null, error: 'Ingresá un nombre comercial de hasta 120 caracteres.' };
  if (rawPhone && !whatsapp) return { profile: null, error: 'Ingresá un número de celular paraguayo válido.' };
  if ([...(bank_name ?? '')].length > 120 || [...(account_holder ?? '')].length > 120 || [...(account_number ?? '')].length > 80 || [...(payment_alias ?? '')].length > 80 || [...(payment_instructions ?? '')].length > 500) return { profile: null, error: 'Revisá la longitud de los datos de pago.' };
  if ((account_number || payment_alias) && !account_holder) return { profile: null, error: 'Indicá el titular de la cuenta o del alias.' };
  if (account_number && !bank_name) return { profile: null, error: 'Indicá el banco de la cuenta.' };
  return { profile: { business_name, whatsapp, bank_name, account_holder, account_number, payment_alias, payment_instructions }, error: '' };
}
export function profileArgs(businessId: string, profile: BusinessProfile) {
  return { p_business_id: businessId, p_business_name: profile.business_name, p_whatsapp: profile.whatsapp,
    p_bank_name: profile.bank_name, p_account_holder: profile.account_holder, p_account_number: profile.account_number,
    p_payment_alias: profile.payment_alias, p_payment_instructions: profile.payment_instructions };
}
export function parentWhatsAppUrl(phone: string | null): string | null {
  if (!phone || !/^\+5959\d{8}$/.test(phone)) return null;
  // Keep the external link generic. Do not include student, private link, token, or amounts.
  return `https://wa.me/${phone.slice(1)}?text=${encodeURIComponent('Hola, quisiera consultar sobre el transporte escolar.')}`;
}
