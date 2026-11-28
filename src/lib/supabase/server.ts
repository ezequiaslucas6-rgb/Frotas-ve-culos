import { cache } from 'react';
import { cookies, headers } from 'next/headers';
import { createServerClient } from '@supabase/ssr';
import type { SupabaseClient } from '@supabase/supabase-js';
import { clienteLocal } from '@/lib/local/cliente';
import { cookieSeguro, modoLocal } from '@/lib/local/modo';
import { COOKIE_SESSAO, lerToken } from '@/lib/local/sessao';
import type { Database } from '@/types/database';
import { getSupabasePublicEnv } from './env';

/**
 * Cliente para Server Components, Server Actions e Route Handlers.
 * Autentica como o USUÁRIO (cookies de sessão) => a RLS do Postgres é sempre aplicada.
 * Memoizado por requisição com React.cache.
 */
export const createClient = cache(async (): Promise<SupabaseClient<Database>> => {
  // cookies() primeiro: marca a rota como dinâmica (nunca pré-renderizada), mesmo se faltar env no build
  const cookieStore = await cookies();

  if (modoLocal()) {
    // PostgreSQL da empresa: o usuário vem do cookie de sessão próprio (veja src/lib/local)
    const claims = await lerToken(cookieStore.get(COOKIE_SESSAO)?.value);
    const h = await headers();
    return clienteLocal(
      { papel: claims ? 'authenticated' : 'anon', uid: claims?.sub ?? null, email: claims?.email ?? null },
      {
        https: cookieSeguro(h.get('x-forwarded-proto')),
        cookies: {
          set: (nome, valor, opcoes) => cookieStore.set(nome, valor, opcoes),
          delete: (nome) => cookieStore.delete(nome),
        },
      },
    );
  }
  const { url, anonKey } = getSupabasePublicEnv();

  return createServerClient<Database>(url, anonKey, {
    cookies: {
      getAll: () => cookieStore.getAll(),
      setAll(cookiesToSet) {
        try {
          cookiesToSet.forEach(({ name, value, options }) => cookieStore.set(name, value, options));
        } catch {
          // Chamado de um Server Component (cookies somente-leitura): o proxy
          // já renova a sessão a cada requisição, então é seguro ignorar.
        }
      },
    },
  });
});
