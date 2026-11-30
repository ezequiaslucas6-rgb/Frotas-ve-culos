import 'server-only';
import { randomUUID } from 'node:crypto';
import { mkdir, readFile, rename, rm, writeFile } from 'node:fs/promises';
import { dirname, join, resolve, sep } from 'node:path';
import { comContexto, comoSistema, type Contexto } from './banco';
import { assinar, conferirAssinatura } from './sessao';

/**
 * MODO LOCAL: fotos e documentos numa pasta do servidor (ARQUIVOS_DIR), no mesmo caminho
 * gravado no banco: <ARQUIVOS_DIR>/<bucket>/<caminho>. É a mesma estrutura que a exportação
 * (migracao/baixar-arquivos.mjs) gera, então a pasta exportada é copiada direto para cá.
 *
 * O índice dos arquivos fica em storage.objects, com as MESMAS regras de acesso (RLS) do
 * Supabase: quem não pode ver/enviar um caminho recebe erro, e as URLs para exibir as fotos
 * são assinadas e expiram (como as do Supabase).
 */

export const BUCKETS = ['checklists', 'veiculos', 'motoristas', 'abastecimentos', 'perfis'] as const;

// (turbopackIgnore: a pasta é só de dados, em tempo de execução; não entra no build)
export const pastaArquivos = () => resolve(/*turbopackIgnore: true*/ process.env.ARQUIVOS_DIR ?? join(/*turbopackIgnore: true*/ process.cwd(), 'dados', 'arquivos'));

export interface ErroArquivo {
  message: string;
  statusCode: string;
  status: number;
  error: string;
}
const erro = (message: string, status: number, nome: string): ErroArquivo => ({ message, status, statusCode: String(status), error: nome });

/** Caminho seguro dentro da pasta (sem "..", barra inicial etc.). */
export function caminhoNoDisco(bucket: string, nome: string): string | null {
  if (!(BUCKETS as readonly string[]).includes(bucket)) return null;
  const partes = nome.split('/');
  if (!nome || nome.length > 512 || partes.some((p) => !p || p === '.' || p === '..' || p.includes('\\') || p.includes('\0'))) return null;
  const base = join(/*turbopackIgnore: true*/ pastaArquivos(), bucket);
  const alvo = resolve(/*turbopackIgnore: true*/ base, ...partes);
  return alvo.startsWith(base + sep) ? alvo : null;
}

const TIPOS: Record<string, string> = { jpg: 'image/jpeg', jpeg: 'image/jpeg', png: 'image/png', webp: 'image/webp', pdf: 'application/pdf' };
export const tipoPorNome = (nome: string) => TIPOS[nome.split('.').pop()?.toLowerCase() ?? ''] ?? 'application/octet-stream';

/* ------------------------------------------------------------------ URLs assinadas */

const rotaArquivo = (bucket: string, nome: string) => `/api/arquivos/${bucket}/${nome.split('/').map(encodeURIComponent).join('/')}`;

export async function urlAssinada(bucket: string, nome: string, segundos: number): Promise<string> {
  const exp = Math.floor(Date.now() / 1000) + Math.max(60, Math.trunc(segundos));
  return `${rotaArquivo(bucket, nome)}?exp=${exp}&sig=${await assinar(`arquivo:${bucket}/${nome}:${exp}`)}`;
}

export async function conferirUrl(bucket: string, nome: string, exp: string | null, sig: string | null): Promise<boolean> {
  const n = Number(exp);
  if (!sig || !Number.isFinite(n) || n < Date.now() / 1000) return false;
  return conferirAssinatura(`arquivo:${bucket}/${nome}:${n}`, sig);
}

/* ------------------------------------------------------------------ operações */

/** Nomes do bucket que o usuário pode ver (RLS de storage.objects). */
async function visiveis(ctx: Contexto, bucket: string, nomes: string[]): Promise<Set<string>> {
  if (!nomes.length) return new Set();
  return comContexto(ctx, async (c) => {
    const r = await c.query<{ name: string }>('select name from storage.objects where bucket_id = $1 and name = any($2)', [bucket, nomes]);
    return new Set(r.rows.map((x) => x.name));
  });
}

export async function enviarArquivo(
  ctx: Contexto,
  bucket: string,
  nome: string,
  conteudo: Buffer,
  opcoes: { contentType?: string; upsert?: boolean },
): Promise<{ data: { path: string; id: string; fullPath: string } | null; error: ErroArquivo | null }> {
  const destino = caminhoNoDisco(bucket, nome);
  if (!destino) return { data: null, error: erro('Invalid key', 400, 'InvalidKey') };
  if (!ctx.uid && ctx.papel !== 'service_role') return { data: null, error: erro('Unauthorized', 401, 'Unauthorized') };

  const regras = await comoSistema(async (c) =>
    (await c.query<{ limite: string | null; tipos: string[] | null }>(
      'select file_size_limit as limite, allowed_mime_types as tipos from storage.buckets where id = $1',
      [bucket],
    )).rows[0],
  );
  if (!regras) return { data: null, error: erro('Bucket not found', 404, 'Bucket not found') };
  const tipo = (opcoes.contentType || tipoPorNome(nome)).split(';')[0]!.trim().toLowerCase();
  if (regras.limite && conteudo.length > Number(regras.limite)) {
    return { data: null, error: erro('The object exceeded the maximum allowed size', 413, 'Payload too large') };
  }
  if (regras.tipos?.length && !regras.tipos.includes(tipo)) {
    return { data: null, error: erro(`mime type ${tipo} is not supported`, 415, 'invalid_mime_type') };
  }

  const temporario = `${destino}.${randomUUID()}.tmp`;
  try {
    const id = await comContexto(ctx, async (c) => {
      const metadata = JSON.stringify({ size: conteudo.length, mimetype: tipo, cacheControl: 'max-age=3600' });
      const sql = opcoes.upsert
        ? `insert into storage.objects (bucket_id, name, owner, owner_id, metadata)
             values ($1, $2, $3, $4, $5::jsonb)
           on conflict (bucket_id, name) do update set metadata = excluded.metadata, updated_at = now()
           returning id`
        : `insert into storage.objects (bucket_id, name, owner, owner_id, metadata)
             values ($1, $2, $3, $4, $5::jsonb) returning id`;
      const r = await c.query<{ id: string }>(sql, [bucket, nome, ctx.uid, ctx.uid, metadata]);
      // grava o arquivo ANTES do commit: se a gravação falhar, o registro também não fica
      await mkdir(/*turbopackIgnore: true*/ dirname(destino), { recursive: true });
      await writeFile(/*turbopackIgnore: true*/ temporario, conteudo);
      await rename(/*turbopackIgnore: true*/ temporario, destino);
      return r.rows[0]!.id;
    });
    return { data: { path: nome, id, fullPath: `${bucket}/${nome}` }, error: null };
  } catch (e) {
    await rm(temporario, { force: true }).catch(() => undefined);
    const pg = e as { code?: string; message?: string };
    if (pg.code === '23505') return { data: null, error: erro('The resource already exists', 409, 'Duplicate') };
    if (pg.code === '42501' || /row-level security/i.test(pg.message ?? '')) {
      return { data: null, error: erro('new row violates row-level security policy', 403, 'Unauthorized') };
    }
    console.error('[arquivos] falha ao gravar', bucket, nome, pg.message);
    return { data: null, error: erro('Internal Server Error', 500, 'InternalError') };
  }
}

/** Cliente de arquivos com a "cara" do supabase.storage, para o servidor. */
export function storageLocal(ctx: Contexto) {
  return {
    from(bucket: string) {
      return {
        upload: async (nome: string, corpo: Blob | ArrayBuffer | Buffer | Uint8Array, opcoes: { contentType?: string; upsert?: boolean } = {}) => {
          const buf =
            corpo instanceof Blob
              ? Buffer.from(await corpo.arrayBuffer())
              : Buffer.isBuffer(corpo)
                ? corpo
                : Buffer.from(corpo instanceof ArrayBuffer ? new Uint8Array(corpo) : corpo);
          return enviarArquivo(ctx, bucket, nome, buf, { contentType: opcoes.contentType ?? (corpo instanceof Blob ? corpo.type : undefined), upsert: opcoes.upsert });
        },

        createSignedUrls: async (nomes: string[], segundos: number) => {
          try {
            const ok = await visiveis(ctx, bucket, nomes);
            const data = await Promise.all(
              nomes.map(async (path) =>
                ok.has(path)
                  ? { path, signedUrl: await urlAssinada(bucket, path, segundos), error: null }
                  : { path, signedUrl: null as unknown as string, error: 'Object not found' },
              ),
            );
            return { data, error: null };
          } catch (e) {
            return { data: null, error: erro((e as Error).message, 500, 'InternalError') };
          }
        },

        createSignedUrl: async (nome: string, segundos: number) => {
          const ok = await visiveis(ctx, bucket, [nome]);
          if (!ok.has(nome)) return { data: null, error: erro('Object not found', 404, 'not_found') };
          return { data: { signedUrl: await urlAssinada(bucket, nome, segundos) }, error: null };
        },

        list: async (prefixo = '', opcoes: { limit?: number; offset?: number; search?: string } = {}) => {
          try {
            const base = prefixo.replace(/\/+$/, '');
            const linhas = await comContexto(ctx, async (c) =>
              (await c.query<{ id: string; name: string; metadata: unknown; created_at: string; updated_at: string }>(
                `select id, name, metadata, to_json(created_at) #>> '{}' as created_at, to_json(updated_at) #>> '{}' as updated_at
                   from storage.objects where bucket_id = $1 and ($2 = '' or name like $2 || '/%') order by name`,
                [bucket, base],
              )).rows,
            );
            const vistos = new Map<string, Record<string, unknown>>();
            for (const l of linhas) {
              const resto = base ? l.name.slice(base.length + 1) : l.name;
              const [primeiro, ...mais] = resto.split('/');
              if (!primeiro || vistos.has(primeiro)) continue;
              vistos.set(
                primeiro,
                mais.length
                  ? { name: primeiro, id: null, updated_at: null, created_at: null, last_accessed_at: null, metadata: null }
                  : { name: primeiro, id: l.id, updated_at: l.updated_at, created_at: l.created_at, last_accessed_at: l.updated_at, metadata: l.metadata },
              );
            }
            let itens = [...vistos.values()];
            if (opcoes.search) itens = itens.filter((i) => String(i.name).includes(opcoes.search!));
            const inicio = opcoes.offset ?? 0;
            return { data: itens.slice(inicio, inicio + (opcoes.limit ?? 100)), error: null };
          } catch (e) {
            return { data: null, error: erro((e as Error).message, 500, 'InternalError') };
          }
        },

        remove: async (nomes: string[]) => {
          try {
            const removidos = await comContexto(ctx, async (c) =>
              (await c.query<{ name: string; id: string }>('delete from storage.objects where bucket_id = $1 and name = any($2) returning name, id', [bucket, nomes])).rows,
            );
            await Promise.all(
              removidos.map((r) => {
                const alvo = caminhoNoDisco(bucket, r.name);
                return alvo ? rm(alvo, { force: true }).catch(() => undefined) : undefined;
              }),
            );
            return { data: removidos.map((r) => ({ name: r.name, id: r.id, bucket_id: bucket })), error: null };
          } catch (e) {
            return { data: null, error: erro((e as Error).message, 500, 'InternalError') };
          }
        },

        download: async (nome: string) => {
          const alvo = caminhoNoDisco(bucket, nome);
          if (!alvo || !(await visiveis(ctx, bucket, [nome])).has(nome)) return { data: null, error: erro('Object not found', 404, 'not_found') };
          try {
            const buf = await readFile(/*turbopackIgnore: true*/ alvo);
            return { data: new Blob([new Uint8Array(buf)], { type: tipoPorNome(nome) }), error: null };
          } catch {
            return { data: null, error: erro('Object not found', 404, 'not_found') };
          }
        },
      };
    },
  };
}
