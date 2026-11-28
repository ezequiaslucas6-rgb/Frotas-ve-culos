import type { SupabaseClient } from '@supabase/supabase-js';
import type { Database } from '@/types/database';

/**
 * MODO LOCAL, no navegador: o mesmo `supabase.storage.from(bucket).upload(...)` que as telas
 * usam, enviando para as rotas do próprio sistema (/api/arquivos), que conferem o login e as
 * regras de acesso no banco. Só a parte de arquivos existe aqui: os dados passam sempre pelo
 * servidor (Server Actions e páginas).
 */

interface ErroNavegador {
  message: string;
  status?: number;
  statusCode?: string;
}

const rota = (bucket: string, caminho: string) => `/api/arquivos/${encodeURIComponent(bucket)}/${caminho.split('/').map(encodeURIComponent).join('/')}`;

async function lerErro(r: Response): Promise<ErroNavegador> {
  const corpo = (await r.json().catch(() => null)) as { message?: string } | null;
  return { message: corpo?.message ?? r.statusText ?? 'Falha no envio', status: r.status, statusCode: String(r.status) };
}

export function clienteNavegadorLocal(): SupabaseClient<Database> {
  const storage = {
    from(bucket: string) {
      return {
        async upload(caminho: string, corpo: Blob | ArrayBuffer, opcoes: { contentType?: string; upsert?: boolean } = {}) {
          try {
            const r = await fetch(rota(bucket, caminho), {
              method: 'POST',
              credentials: 'same-origin',
              headers: {
                'Content-Type': opcoes.contentType ?? (corpo instanceof Blob && corpo.type ? corpo.type : 'application/octet-stream'),
                'x-upsert': opcoes.upsert ? 'true' : 'false',
              },
              body: corpo,
            });
            if (!r.ok) return { data: null, error: await lerErro(r) };
            return { data: (await r.json()) as { path: string; id: string; fullPath: string }, error: null };
          } catch (e) {
            // sem status: o app trata como falha de rede (tenta de novo quando a internet voltar)
            return { data: null, error: { message: e instanceof Error ? e.message : 'Falha de rede' } };
          }
        },
        async createSignedUrls(caminhos: string[], segundos: number) {
          try {
            const r = await fetch('/api/arquivos/assinar', {
              method: 'POST',
              credentials: 'same-origin',
              headers: { 'Content-Type': 'application/json' },
              body: JSON.stringify({ bucket, caminhos, segundos }),
            });
            if (!r.ok) return { data: null, error: await lerErro(r) };
            return { data: (await r.json()) as { path: string; signedUrl: string; error: string | null }[], error: null };
          } catch (e) {
            return { data: null, error: { message: e instanceof Error ? e.message : 'Falha de rede' } };
          }
        },
      };
    },
  };
  const indisponivel = () => {
    throw new Error('No modo local, os dados são lidos e gravados pelo servidor.');
  };
  return { storage, from: indisponivel, rpc: indisponivel, auth: {} } as unknown as SupabaseClient<Database>;
}
