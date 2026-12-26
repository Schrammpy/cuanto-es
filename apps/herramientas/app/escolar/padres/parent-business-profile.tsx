'use client';

import { useState } from 'react';
import { parentWhatsAppUrl, parseProfileDetails } from '../business-profile';
import styles from '../business-profile.module.css';

export default function ParentBusinessProfile({ profile }: { profile: unknown }) {
  const [copyNotice, setCopyNotice] = useState('');
  const details = parseProfileDetails(profile);
  if (!details) return null; // A missing profile must not break the existing private card.
  const whatsapp = parentWhatsAppUrl(details.whatsapp);
  const rows = [
    { label: 'Banco', value: details.bank_name, copy: false },
    { label: 'Titular', value: details.account_holder, copy: false },
    { label: 'Número de cuenta', value: details.account_number, copy: true },
    { label: 'Alias', value: details.payment_alias, copy: true },
  ].filter(row => !!row.value);
  const hasPaymentDetails = rows.length > 0 || !!details.payment_instructions;
  if (!hasPaymentDetails && !whatsapp) return null;
  async function copy(label: string, value: string) {
    try {
      await navigator.clipboard.writeText(value);
      setCopyNotice(`${label} copiado.`);
    } catch { setCopyNotice('No se pudo copiar automáticamente. Seleccioná el texto y copialo manualmente.'); }
  }
  return <section className={`card ${styles.family}`}>
    <span className="eyebrow">MI TRANSPORTE</span>
    <h2>{hasPaymentDetails ? 'Datos para realizar el pago' : 'Contacto del transportista'}</h2>
    {hasPaymentDetails && <>
      {!!rows.length && <dl>{rows.map(row => <div key={row.label}><dt>{row.label}</dt><dd><span>{row.value}</span>{row.copy && row.value && <button type="button" className={`secondary ${styles.copy}`} aria-label={`Copiar ${row.label.toLowerCase()}`} onClick={() => void copy(row.label, row.value!)}>Copiar</button>}</dd></div>)}</dl>}
      {details.payment_instructions && <p className={styles.instructions}>{details.payment_instructions}</p>}
      {copyNotice && <p className="note" role="status">{copyNotice}</p>}
      <p className="note">Estos datos los configura tu transportista. Verificá el destinatario antes de transferir. CuantoEs no recibe ni procesa pagos.</p>
    </>}
    {whatsapp && <div className={styles.contact}><p className="muted">WhatsApp: {details.whatsapp}</p><a className="parent-wa" href={whatsapp} target="_blank" rel="noopener noreferrer" referrerPolicy="no-referrer">Contactar al transportista por WhatsApp</a></div>}
  </section>;
}
