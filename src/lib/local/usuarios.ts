import 'server-only';
import bcrypt from 'bcryptjs';
import { comoSistema } from './banco';

/**
 * MODO LOCAL: logins na tabela auth.users (a mesma que veio do Supabase na migração).
 * A senha fica em encrypted_password como hash bcrypt — o mesmo formato do Supabase, então
 * quem já tinha senha continua entrando com ela.
 */

export interface UsuarioAuth {
  id: string;
  email: string | null;
  created_at: string | null;
  last_sign_in_at: string | null;
  user_metadata: Record<string, unknown>;
  app_metadata: Record<string, unknown>;
}

export interface ErroAuth {
  message: string;
  status: number;
  code: string;
}

const erro = (message: string, status: number, code: string): ErroAuth => ({ message, status, code });

const COLUNAS = `id, email, created_at, last_sign_in_at,
  coalesce(raw_user_meta_data, '{}'::jsonb) as user_metadata, coalesce(raw_app_meta_data, '{}'::jsonb) as app_metadata`;

const normalizarEmail = (email: string) => email.trim().toLowerCase();
const hash = (senha: string) => bcrypt.hash(senha, 10);

let hashFalso: string | undefined;

const ehDuplicado = (e: unknown) => (e as { code?: string })?.code === '23505';

/* Contra quem tenta adivinhar senhas: no máximo 10 erros por e-mail a cada 15 minutos. */
const MAX_ERROS = 10;
const JANELA_MS = 15 * 60 * 1000;
const erros = new Map<string, { n: number; desde: number }>();

function bloqueadoPorErros(email: string): boolean {
  const e = erros.get(email);
  if (!e) return false;
  if (Date.now() - e.desde > JANELA_MS) {
    erros.delete(email);
    return false;
  }
  return e.n >= MAX_ERROS;
}

function registrarErro(email: string) {
  const agora = Date.now();
  if (erros.size > 10_000) for (const [k, v] of erros) if (agora - v.desde > JANELA_MS) erros.delete(k);
  const e = erros.get(email);
  if (!e || agora - e.desde > JANELA_MS) erros.set(email, { n: 1, desde: agora });
  else e.n++;
}

/** Confere e-mail e senha. Devolve o usuário ou null (sem dizer qual dos dois errou). */
export async function verificarSenha(email: string, senha: string): Promise<UsuarioAuth | null> {
  const chave = normalizarEmail(email);
  if (bloqueadoPorErros(chave)) return null;
  const linha = await comoSistema(async (c) => {
    const r = await c.query<UsuarioAuth & { encrypted_password: string | null; bloqueado: boolean }>(
      `select ${COLUNAS}, encrypted_password,
              (deleted_at is not null or (banned_until is not null and banned_until > now())) as bloqueado
         from auth.users where lower(email) = $1 limit 1`,
      [normalizarEmail(email)],
    );
    return r.rows[0] ?? null;
  });
  // compara mesmo sem usuário (tempo parecido nos dois casos)
  hashFalso ??= bcrypt.hashSync('senha-que-nao-existe', 10);
  const alvo = linha?.encrypted_password || hashFalso;
  const confere = await bcrypt.compare(senha, alvo).catch(() => false);
  if (!linha || !confere || linha.bloqueado) {
    registrarErro(chave);
    return null;
  }
  erros.delete(chave);
  await comoSistema((c) => c.query('update auth.users set last_sign_in_at = now() where id = $1', [linha.id])).catch(() => undefined);
  return { id: linha.id, email: linha.email, created_at: linha.created_at, last_sign_in_at: linha.last_sign_in_at, user_metadata: linha.user_metadata, app_metadata: linha.app_metadata };
}

export async function criarUsuario(dados: {
  email: string;
  password: string;
  user_metadata?: Record<string, unknown>;
}): Promise<{ user: UsuarioAuth | null; error: ErroAuth | null }> {
  try {
    const user = await comoSistema(async (c) => {
      const r = await c.query<UsuarioAuth>(
        `insert into auth.users (email, encrypted_password, email_confirmed_at, raw_user_meta_data, raw_app_meta_data)
         values ($1, $2, now(), $3::jsonb, '{"provider":"email","providers":["email"]}'::jsonb)
         returning ${COLUNAS}`,
        [normalizarEmail(dados.email), await hash(dados.password), JSON.stringify(dados.user_metadata ?? {})],
      );
      return r.rows[0]!;
    });
    return { user, error: null };
  } catch (e) {
    return ehDuplicado(e)
      ? { user: null, error: erro('A user with this email address has already been registered', 422, 'email_exists') }
      : (console.error('[usuarios]', (e as Error).message), { user: null, error: erro((e as Error).message, 500, 'unexpected_failure') });
  }
}

export async function atualizarUsuario(
  id: string,
  dados: { email?: string; password?: string; user_metadata?: Record<string, unknown> },
): Promise<{ user: UsuarioAuth | null; error: ErroAuth | null }> {
  try {
    const user = await comoSistema(async (c) => {
      const r = await c.query<UsuarioAuth>(
        `update auth.users set
            email = coalesce($2, email),
            encrypted_password = coalesce($3, encrypted_password),
            raw_user_meta_data = case when $4::jsonb is null then raw_user_meta_data
                                      else coalesce(raw_user_meta_data, '{}'::jsonb) || $4::jsonb end,
            updated_at = now()
          where id = $1 returning ${COLUNAS}`,
        [
          id,
          dados.email ? normalizarEmail(dados.email) : null,
          dados.password ? await hash(dados.password) : null,
          dados.user_metadata ? JSON.stringify(dados.user_metadata) : null,
        ],
      );
      return r.rows[0] ?? null;
    });
    if (!user) return { user: null, error: erro('User not found', 404, 'user_not_found') };
    return { user, error: null };
  } catch (e) {
    return ehDuplicado(e)
      ? { user: null, error: erro('A user with this email address has already been registered', 422, 'email_exists') }
      : (console.error('[usuarios]', (e as Error).message), { user: null, error: erro((e as Error).message, 500, 'unexpected_failure') });
  }
}

/** Apaga o login (o perfil cai em cascata). Falha se houver histórico que o impeça (ex.: checklists). */
export async function apagarUsuario(id: string): Promise<{ error: ErroAuth | null }> {
  try {
    const n = await comoSistema(async (c) => (await c.query('delete from auth.users where id = $1', [id])).rowCount ?? 0);
    return { error: n ? null : erro('User not found', 404, 'user_not_found') };
  } catch (e) {
    console.error('[usuarios]', (e as Error).message);
    return { error: erro((e as Error).message, 500, 'unexpected_failure') };
  }
}

export async function listarUsuarios(pagina = 1, porPagina = 50): Promise<UsuarioAuth[]> {
  return comoSistema(async (c) => {
    const r = await c.query<UsuarioAuth>(
      `select ${COLUNAS} from auth.users where deleted_at is null order by created_at limit $1 offset $2`,
      [porPagina, Math.max(0, (pagina - 1) * porPagina)],
    );
    return r.rows;
  });
}

export async function buscarUsuario(id: string): Promise<UsuarioAuth | null> {
  return comoSistema(async (c) => (await c.query<UsuarioAuth>(`select ${COLUNAS} from auth.users where id = $1`, [id])).rows[0] ?? null);
}
