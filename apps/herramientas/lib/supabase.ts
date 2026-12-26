import { createClient, type SupabaseClient } from '@supabase/supabase-js';

let browserClient: SupabaseClient | undefined;
export function getBrowserClient(): SupabaseClient {
  if (typeof window === 'undefined') throw new Error('Solo disponible en el navegador.');
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const key = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  if (!url || !key) throw new Error('Falta configurar la URL o la clave publica de Supabase.');
  if (key.startsWith('sb_secret_')) throw new Error('No utilices una clave secreta en el navegador.');
  // Reject legacy JWT service-role keys as well. This is a guardrail, not an authorization check.
  if (key.split('.').length === 3) {
    try {
      const payload = key.split('.')[1].replace(/-/g, '+').replace(/_/g, '/');
      if (JSON.parse(atob(payload)).role !== 'anon') throw new Error('role');
    } catch { throw new Error('La clave JWT debe ser la clave anon publica.'); }
  }
  browserClient ??= createClient(url, key, { auth: {
    storageKey: 'cuantoes-herramientas-auth-v1', persistSession: true,
    autoRefreshToken: true, detectSessionInUrl: false,
  } });
  return browserClient;
}
