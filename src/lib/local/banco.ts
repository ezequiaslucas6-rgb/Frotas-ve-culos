import 'server-only';
import { Pool, type PoolClient } from 'pg';

/**
 * MODO LOCAL (sem Supabase): conexão direta com o PostgreSQL da empresa.
 *
 * Ativado quando existe DATABASE_URL no ambiente. Toda consulta roda numa transação com o
 * papel e o usuário da requisição — exatamente como o Supabase faz —, então as regras de
 * acesso do banco (RLS: cada filial só vê o que é dela, o motorista só o próprio veículo)
 * continuam valendo sem mudar uma linha de SQL:
 *
 *   set local role authenticated;  request.jwt.claim.sub = <id do usuário>  => auth.uid()
 *
 * Tarefas de sistema (cron, criar logins) usam o papel service_role, que ignora a RLS.
 */

export type Papel = 'authenticated' | 'service_role' | 'anon';

export interface Contexto {
  papel: Papel;
  uid: string | null;
  email?: string | null;
}

export { modoLocal } from './modo';

const g = globalThis as unknown as { __frotasPool?: Pool };

function pool(): Pool {
  if (!g.__frotasPool) {
    const url = process.env.DATABASE_URL;
    if (!url) throw new Error('DATABASE_URL não configurada.');
    g.__frotasPool = new Pool({
      connectionString: url,
      max: Number(process.env.DATABASE_POOL_MAX ?? 10),
      idleTimeoutMillis: 30_000,
      connectionTimeoutMillis: 10_000,
      application_name: 'frotas',
    });
    g.__frotasPool.on('error', (e) => console.error('[banco] conexão ociosa caiu:', e.message));
  }
  return g.__frotasPool;
}

/** Executa `fn` numa transação com o papel/usuário do contexto (a RLS vale como no Supabase). */
export async function comContexto<T>(ctx: Contexto, fn: (c: PoolClient) => Promise<T>): Promise<T> {
  const c = await pool().connect();
  try {
    await c.query('begin');
    const claims = JSON.stringify({ sub: ctx.uid ?? undefined, email: ctx.email ?? undefined, role: ctx.papel });
    await c.query(
      `select set_config('role', $1, true), set_config('request.jwt.claim.sub', $2, true),
              set_config('request.jwt.claims', $3, true), set_config('timezone', 'UTC', true)`,
      [ctx.papel, ctx.uid ?? '', claims],
    );
    const r = await fn(c);
    await c.query('commit');
    return r;
  } catch (e) {
    await c.query('rollback').catch(() => undefined);
    throw e;
  } finally {
    c.release();
  }
}

/** Consulta direta como sistema (ignora a RLS). Para login, cron e administração de usuários. */
export async function comoSistema<T>(fn: (c: PoolClient) => Promise<T>): Promise<T> {
  return comContexto({ papel: 'service_role', uid: null }, fn);
}

export interface ErroBanco {
  message: string;
  code: string;
  details: string | null;
  hint: string | null;
}

/** Erro do Postgres no mesmo formato que o Supabase devolve (o app trata pelo `code`). */
export function erroBanco(e: unknown): ErroBanco {
  const pg = e as { message?: string; code?: string; detail?: string; hint?: string };
  return {
    message: pg?.message ?? String(e),
    code: pg?.code ?? 'LOCAL',
    details: pg?.detail ?? null,
    hint: pg?.hint ?? null,
  };
}

/* ------------------------------------------------------------------ estrutura (cache) */

export interface ChaveEstrangeira {
  nome: string;
  origem: string;
  colunasOrigem: string[];
  destino: string;
  colunasDestino: string[];
}

export interface FuncaoInfo {
  retornaConjunto: boolean;
  retornaVoid: boolean;
  /** nome do parâmetro -> tipo (para mandar json/jsonb como texto JSON) */
  tipos: Record<string, string>;
}

let estrutura: Promise<{ fks: ChaveEstrangeira[]; funcoes: Map<string, FuncaoInfo> }> | null = null;

/** Chaves estrangeiras e funções do schema public (para os "embeds" e as RPCs). Lido uma vez. */
export function lerEstrutura() {
  if (!estrutura) {
    estrutura = comoSistema(async (c) => {
      const fks = await c.query<{ nome: string; origem: string; co: string[]; destino: string; cd: string[] }>(`
        select k.conname as nome, s.relname as origem, t.relname as destino,
               array(select a.attname::text from unnest(k.conkey) with ordinality x(n, o)
                       join pg_attribute a on a.attrelid = k.conrelid and a.attnum = x.n order by x.o) as co,
               array(select a.attname::text from unnest(k.confkey) with ordinality x(n, o)
                       join pg_attribute a on a.attrelid = k.confrelid and a.attnum = x.n order by x.o) as cd
          from pg_constraint k
          join pg_class s on s.oid = k.conrelid join pg_namespace sn on sn.oid = s.relnamespace
          join pg_class t on t.oid = k.confrelid join pg_namespace tn on tn.oid = t.relnamespace
         where k.contype = 'f' and sn.nspname = 'public' and tn.nspname = 'public'`);
      const fn = await c.query<{ nome: string; conjunto: boolean; retorno: string; args: string[] | null; tipos: string[] | null }>(`
        select p.proname as nome, p.proretset as conjunto, format_type(p.prorettype, null) as retorno,
               p.proargnames as args,
               array(select format_type(t, null) from unnest(p.proargtypes) t) as tipos
          from pg_proc p join pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'public'`);
      const funcoes = new Map<string, FuncaoInfo>();
      for (const f of fn.rows) {
        const tipos: Record<string, string> = {};
        (f.args ?? []).forEach((a, i) => {
          if (a && f.tipos?.[i]) tipos[a] = f.tipos[i]!;
        });
        funcoes.set(f.nome, { retornaConjunto: f.conjunto, retornaVoid: f.retorno === 'void', tipos });
      }
      return {
        fks: fks.rows.map((r) => ({ nome: r.nome, origem: r.origem, colunasOrigem: r.co, destino: r.destino, colunasDestino: r.cd })),
        funcoes,
      };
    }).catch((e) => {
      estrutura = null;
      throw e;
    });
  }
  return estrutura;
}
