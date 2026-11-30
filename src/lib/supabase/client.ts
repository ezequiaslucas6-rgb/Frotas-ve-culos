import { createBrowserClient } from '@supabase/ssr';
import type { SupabaseClient } from '@supabase/supabase-js';
import { clienteNavegadorLocal } from '@/lib/local/navegador';
import { navegadorModoLocal } from '@/lib/local/modo';
import type { Database } from '@/types/database';
import { getSupabasePublicEnv } from './env';

/**
 * Cliente do browser (Client Components). Usa a sessão do usuário => a RLS se aplica.
 * No MODO LOCAL (build sem NEXT_PUBLIC_SUPABASE_URL) as fotos vão para as rotas /api/arquivos
 * do próprio sistema.
 */
export function createClient(): SupabaseClient<Database> {
  if (navegadorModoLocal()) return clienteNavegadorLocal();
  const { url, anonKey } = getSupabasePublicEnv();
  return createBrowserClient<Database>(url, anonKey);
}
