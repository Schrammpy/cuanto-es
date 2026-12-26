import { createClient, type SupabaseClient } from '@supabase/supabase-js';

let browserClient: SupabaseClient | undefined;
function publicConfig() {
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
  return { url, key };
}

export function getBrowserClient(): SupabaseClient {
  const { url, key } = publicConfig();
  browserClient ??= createClient(url, key, { auth: {
    storageKey: 'cuantoes-herramientas-auth-v1', persistSession: true,
    autoRefreshToken: true, detectSessionInUrl: false,
  } });
  return browserClient;
}

// Recovery uses a separate PKCE verifier and an in-memory session. Never
// replace the normal Escolar/Admin client or persist recovery access tokens.
const RECOVERY_KEY = 'cuantoes-herramientas-recovery-v1';
export function createRecoveryClient() {
  const { url, key } = publicConfig();
  const memory = new Map<string, string>();
  const isVerifier = (name: string) => name.startsWith(`${RECOVERY_KEY}-code-verifier`);
  // Only the verifier needs to survive the email link opening a new tab.
  const storage = {
    getItem(name: string) { return isVerifier(name) ? window.localStorage.getItem(name) : memory.get(name) ?? null; },
    setItem(name: string, value: string) { if (isVerifier(name)) window.localStorage.setItem(name, value); else memory.set(name, value); },
    removeItem(name: string) { if (isVerifier(name)) window.localStorage.removeItem(name); else memory.delete(name); },
  };
  return createClient(url, key, { auth: {
    storageKey: RECOVERY_KEY, storage, flowType: 'pkce',
    persistSession: true, autoRefreshToken: false, detectSessionInUrl: false,
  } });
}
