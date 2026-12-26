'use client';

import { useEffect, useRef, useState, type FormEvent } from 'react';
import { getBrowserClient } from '@/lib/supabase';
import { parseBusinessProfile, profileArgs, toDraft, validateDraft, type BusinessProfile, type ProfileDraft } from './business-profile';
import styles from './business-profile.module.css';

type Props = { businessId: string; isOwner: boolean; onSaved: (profile: BusinessProfile) => void; onBusyChange: (busy: boolean) => void };
const fields = [
  { key: 'business_name', label: 'Nombre comercial', max: 120, placeholder: 'Nombre de tu transporte' },
  { key: 'whatsapp', label: 'WhatsApp del transportista', max: 32, placeholder: '0981 000 000' },
  { key: 'bank_name', label: 'Banco', max: 120, placeholder: 'Nombre del banco' },
  { key: 'account_holder', label: 'Titular de la cuenta o alias', max: 120, placeholder: 'Nombre del titular' },
  { key: 'account_number', label: 'Número de cuenta', max: 80, placeholder: 'Número de cuenta (opcional)' },
  { key: 'payment_alias', label: 'Alias', max: 80, placeholder: 'Alias de pago (opcional)' },
] as const;

export default function BusinessProfileManager({ businessId, isOwner, onSaved, onBusyChange }: Props) {
  const [saved, setSaved] = useState<BusinessProfile | null>(null);
  const [draft, setDraft] = useState<ProfileDraft | null>(null);
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  const [uncertain, setUncertain] = useState(false);
  const [reload, setReload] = useState(0);
  const version = useRef(0);
  const running = useRef(false);

  useEffect(() => {
    const v = ++version.current;
    let alive = true;
    async function load() {
      setLoading(true); setError(''); setNotice(''); setSaved(null); setDraft(null);
      try {
        const { data, error: rpcError } = await getBrowserClient().rpc('cuantoes_escolar_get_business_profile', { p_business_id: businessId });
        if (!alive || v !== version.current) return;
        if (rpcError) {
          setError(rpcError.code === '42501' ? 'No tenés permiso para consultar este transporte.' : 'No pudimos consultar tu perfil. Volvé a intentar.');
          return;
        }
        const profile = parseBusinessProfile(data);
        if (!profile) { setError('La respuesta del perfil no es válida. Verificá la Entrega 10A.'); return; }
        setSaved(profile); setDraft(toDraft(profile)); setUncertain(false);
      } catch {
        if (alive && v === version.current) setError('No se pudo conectar. Volvé a intentar.');
      } finally {
        if (alive && v === version.current) setLoading(false);
      }
    }
    void load();
    return () => { alive = false; version.current++; };
  }, [businessId, reload]);

  const dirty = !!draft && !!saved && JSON.stringify(draft) !== JSON.stringify(toDraft(saved));
  function change(key: keyof ProfileDraft, value: string) {
    setDraft(previous => previous ? { ...previous, [key]: value } : previous);
    setNotice(''); setError('');
  }
  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!isOwner || !draft || !saved || !dirty || running.current || uncertain) return;
    const checked = validateDraft(draft);
    if (!checked.profile) { setError(checked.error); return; }
    if (!window.confirm('Verificá el WhatsApp y los datos bancarios. Los cambios serán visibles para las familias con acceso autorizado. ¿Guardar configuración?')) return;
    const v = version.current;
    running.current = true; setSaving(true); onBusyChange(true); setError(''); setNotice('');
    try {
      const { data, error: rpcError } = await getBrowserClient().rpc('cuantoes_escolar_update_business_profile', profileArgs(businessId, checked.profile));
      if (v !== version.current) return;
      if (rpcError) {
        if (rpcError.code === '42501') { setError('No tenés permiso para modificar este transporte.'); return; }
        if (rpcError.code === '22023' || rpcError.code === '23514') { setError('Los datos no cumplen las validaciones. Revisá el formulario.'); return; }
        setUncertain(true); setError('No pudimos confirmar si se guardaron los datos. Consultá nuevamente antes de editar.'); return;
      }
      const profile = parseBusinessProfile(data);
      if (!profile) { setUncertain(true); setError('No pudimos verificar la respuesta. Consultá nuevamente antes de editar.'); return; }
      setSaved(profile); setDraft(toDraft(profile)); setNotice('Configuración guardada. Las familias pueden consultar los datos actualizados.');
      onSaved(profile);
    } catch {
      if (v === version.current) { setUncertain(true); setError('No pudimos confirmar si se guardaron los datos. Consultá nuevamente antes de editar.'); }
    } finally {
      running.current = false; onBusyChange(false);
      if (v === version.current) setSaving(false);
    }
  }
  return <section className={`card ${styles.editor}`} aria-busy={loading || saving}>
    <div className="section-heading"><div><span className="eyebrow">MI TRANSPORTE</span><h2>Configuración de mi transporte</h2><p className="muted">Administrá tu información comercial y los datos que compartís con las familias.</p></div></div>
    {loading ? <p role="status">Consultando configuración…</p> : !draft || !saved ? <><p className="error" role="alert">{error || 'No se pudo consultar la configuración.'}</p><button className="secondary" onClick={() => setReload(n => n + 1)}>Volver a consultar</button></> : <>
      {!isOwner && <p className="note">Solo el propietario puede modificar estos datos. Tu acceso es de consulta.</p>}
      <form onSubmit={submit}>
        <fieldset disabled={!isOwner || saving || uncertain}>
          <legend>Información comercial</legend>
          <div className="form-grid">{fields.slice(0, 2).map(field => <div key={field.key}><label htmlFor={`profile-${field.key}`}>{field.label}{field.key === 'business_name' ? ' (obligatorio)' : ''}</label><input id={`profile-${field.key}`} value={draft[field.key]} onChange={e => change(field.key, e.target.value)} required={field.key === 'business_name'} maxLength={field.max} type={field.key === 'whatsapp' ? 'tel' : 'text'} placeholder={field.placeholder} autoComplete="off" /></div>)}</div>
        </fieldset>
        <fieldset disabled={!isOwner || saving || uncertain}>
          <legend>Datos para recibir pagos</legend>
          <p className="muted">Opcional. Las familias realizan sus pagos directamente a tu transporte.</p>
          <div className="form-grid">{fields.slice(2).map(field => <div key={field.key}><label htmlFor={`profile-${field.key}`}>{field.label}</label><input id={`profile-${field.key}`} value={draft[field.key]} onChange={e => change(field.key, e.target.value)} maxLength={field.max} placeholder={field.placeholder} autoComplete="off" /></div>)}</div>
          <label htmlFor="profile-instructions">Instrucciones adicionales</label><textarea id="profile-instructions" rows={3} maxLength={500} value={draft.payment_instructions} onChange={e => change('payment_instructions', e.target.value)} placeholder="Por ejemplo: enviame el comprobante por WhatsApp." />
          <small className="muted">{draft.payment_instructions.length}/500 caracteres</small>
        </fieldset>
        <p className="note">Verificá los datos antes de guardar. Solo se comparten con familias que tienen acceso a su tarjeta privada. No ingreses claves, PIN ni credenciales bancarias. CuantoEs no recibe ni intermedia pagos.</p>
        {error && <p className="error" role="alert">{error}</p>}
        {notice && <p className="success-message" role="status">{notice}</p>}
        <div className="form-actions">
          <button type="button" className="secondary" disabled={saving} onClick={() => { if (!dirty || uncertain || window.confirm('¿Descartar los cambios sin guardar y consultar nuevamente?')) setReload(n => n + 1); }}>Actualizar datos</button>
          {isOwner && <button className="primary" type="submit" disabled={saving || uncertain || !dirty}>{saving ? 'Guardando…' : 'Guardar configuración'}</button>}
        </div>
      </form>
    </>}
  </section>;
}
