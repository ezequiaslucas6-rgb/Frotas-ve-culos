import 'server-only';
import type { SupabaseClient } from '@supabase/supabase-js';
import type { Database } from '@/types/database';
import type { Contexto } from './banco';
import { ConsultaLocal, rpcLocal } from './consulta';
import { storageLocal } from './arquivos';
import { COOKIE_SESSAO, criarToken, opcoesCookie } from './sessao';
import { apagarUsuario, atualizarUsuario, buscarUsuario, criarUsuario, listarUsuarios, verificarSenha } from './usuarios';

/**
 * MODO LOCAL: um objeto com a mesma "cara" do cliente do Supabase (from, rpc, auth, storage),
 * por cima do PostgreSQL e da pasta de arquivos do servidor. As telas e ações do sistema usam
 * este objeto sem saber se o banco é o Supabase ou o PostgreSQL da empresa.
 */

export interface PoteDeCookies {
  set(nome: string, valor: string, opcoes: Record<string, unknown>): void;
  delete(nome: string): void;
}

type Cliente = SupabaseClient<Database>;

const usuarioPublico = (u: { id: string; email: string | null; created_at?: string | null; last_sign_in_at?: string | null; user_metadata?: unknown; app_metadata?: unknown }) => ({
  id: u.id,
  email: u.email ?? undefined,
  created_at: u.created_at ?? undefined,
  last_sign_in_at: u.last_sign_in_at ?? undefined,
  user_metadata: u.user_metadata ?? {},
  app_metadata: u.app_metadata ?? {},
  aud: 'authenticated',
  role: 'authenticated',
});

const semSessao = { message: 'Auth session missing!', status: 400, code: 'session_not_found' };

/** Cliente do USUÁRIO da requisição (a RLS vale). `cookies` permite login/logout (Server Actions). */
export function clienteLocal(ctx: Contexto, opts: { cookies?: PoteDeCookies; https?: boolean } = {}): Cliente {
  const cliente = {
    from: (tabela: string) => new ConsultaLocal(ctx, tabela),
    rpc: (funcao: string, args?: Record<string, unknown>) => rpcLocal(ctx, funcao, args),
    storage: storageLocal(ctx),
    auth: {
      getClaims: async () =>
        ctx.uid
          ? { data: { claims: { sub: ctx.uid, email: ctx.email ?? undefined, role: 'authenticated' } }, error: null }
          : { data: null, error: null },

      getUser: async () => {
        if (!ctx.uid) return { data: { user: null }, error: semSessao };
        const u = await buscarUsuario(ctx.uid);
        return u ? { data: { user: usuarioPublico(u) }, error: null } : { data: { user: null }, error: semSessao };
      },

      signInWithPassword: async ({ email, password }: { email: string; password: string }) => {
        const u = await verificarSenha(email, password);
        if (!u) return { data: { user: null, session: null }, error: { message: 'Invalid login credentials', status: 400, code: 'invalid_credentials' } };
        // o mesmo cliente passa a responder como o usuário logado (ex.: getSession logo depois)
        ctx.uid = u.id;
        ctx.email = u.email;
        ctx.papel = 'authenticated';
        if (opts.cookies) opts.cookies.set(COOKIE_SESSAO, await criarToken({ id: u.id, email: u.email }), opcoesCookie(Boolean(opts.https)));
        return { data: { user: usuarioPublico(u), session: { user: usuarioPublico(u) } }, error: null };
      },

      signOut: async () => {
        if (opts.cookies) {
          try {
            opts.cookies.delete(COOKIE_SESSAO);
          } catch {
            // Server Component: cookies somente-leitura
          }
        }
        ctx.uid = null;
        ctx.email = null;
        return { error: null };
      },

      updateUser: async (dados: { password?: string; email?: string; data?: Record<string, unknown> }) => {
        if (!ctx.uid) return { data: { user: null }, error: semSessao };
        const { user, error } = await atualizarUsuario(ctx.uid, { password: dados.password, email: dados.email, user_metadata: dados.data });
        return { data: { user: user ? usuarioPublico(user) : null }, error };
      },

      admin: {
        createUser: async (dados: { email: string; password: string; user_metadata?: Record<string, unknown> }) => {
          if (ctx.papel !== 'service_role') return { data: { user: null }, error: { message: 'Not allowed', status: 403, code: 'not_admin' } };
          const { user, error } = await criarUsuario(dados);
          return { data: { user: user ? usuarioPublico(user) : null }, error };
        },
        updateUserById: async (id: string, dados: { email?: string; password?: string; user_metadata?: Record<string, unknown> }) => {
          if (ctx.papel !== 'service_role') return { data: { user: null }, error: { message: 'Not allowed', status: 403, code: 'not_admin' } };
          const { user, error } = await atualizarUsuario(id, dados);
          return { data: { user: user ? usuarioPublico(user) : null }, error };
        },
        deleteUser: async (id: string) => {
          if (ctx.papel !== 'service_role') return { data: null, error: { message: 'Not allowed', status: 403, code: 'not_admin' } };
          const { error } = await apagarUsuario(id);
          return { data: error ? null : { user: null }, error };
        },
        listUsers: async ({ page = 1, perPage = 50 }: { page?: number; perPage?: number } = {}) => {
          if (ctx.papel !== 'service_role') return { data: { users: [] }, error: { message: 'Not allowed', status: 403, code: 'not_admin' } };
          const users = (await listarUsuarios(page, perPage)).map(usuarioPublico);
          return { data: { users, aud: 'authenticated' }, error: null };
        },
        getUserById: async (id: string) => {
          const u = await buscarUsuario(id);
          return u ? { data: { user: usuarioPublico(u) }, error: null } : { data: { user: null }, error: { message: 'User not found', status: 404, code: 'user_not_found' } };
        },
      },
    },
  };
  return cliente as unknown as Cliente;
}

/** Cliente de SISTEMA (ignora a RLS): o equivalente à service role key. */
export function clienteAdminLocal(): Cliente {
  return clienteLocal({ papel: 'service_role', uid: null });
}
