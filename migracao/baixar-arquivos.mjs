#!/usr/bin/env node
/**
 * Baixa TODOS os arquivos do Storage do Supabase (fotos de checklist, veículos, motoristas/CNH,
 * cupons de abastecimento e fotos de perfil) para uma pasta local, mantendo os caminhos:
 *
 *   <destino>/<bucket>/<caminho do arquivo>
 *
 * É o mesmo caminho gravado nas tabelas (ex.: checklist_fotos.foto_url = "<filial>/<checklist>/frente.jpg"
 * fica em <destino>/checklists/<filial>/<checklist>/frente.jpg).
 *
 * Sem dependências (Node 18+). Pode rodar de novo: o que já foi baixado (mesmo tamanho) é pulado.
 *
 *   SUPABASE_URL=https://xxxx.supabase.co SUPABASE_SERVICE_ROLE_KEY=... node baixar-arquivos.mjs ./arquivos
 *
 * Ao final grava <destino>/indice-arquivos.csv (bucket, caminho, bytes) e mostra o total por bucket.
 */
import { mkdir, stat, writeFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';

const BUCKETS = ['checklists', 'veiculos', 'motoristas', 'abastecimentos', 'perfis'];
const url = (process.env.SUPABASE_URL ?? process.env.NEXT_PUBLIC_SUPABASE_URL ?? '').replace(/\/+$/, '');
const chave = process.env.SUPABASE_SERVICE_ROLE_KEY ?? '';
const destino = process.argv[2] ?? './arquivos';
const PARALELO = 6;

if (!url || !chave) {
  console.error('Defina SUPABASE_URL (ou NEXT_PUBLIC_SUPABASE_URL) e SUPABASE_SERVICE_ROLE_KEY.');
  process.exit(2);
}
const cabecalhos = { apikey: chave, Authorization: `Bearer ${chave}` };

async function tentar(fn, tentativas = 4) {
  for (let i = 1; ; i++) {
    try {
      return await fn();
    } catch (e) {
      if (i >= tentativas) throw e;
      await new Promise((r) => setTimeout(r, 1000 * i * i));
    }
  }
}

/** Lista um "diretório" do bucket (pastas vêm com id null). */
async function listar(bucket, prefixo) {
  const itens = [];
  for (let offset = 0; ; offset += 1000) {
    const pagina = await tentar(async () => {
      const r = await fetch(`${url}/storage/v1/object/list/${bucket}`, {
        method: 'POST',
        headers: { ...cabecalhos, 'Content-Type': 'application/json' },
        body: JSON.stringify({ prefix: prefixo, limit: 1000, offset, sortBy: { column: 'name', order: 'asc' } }),
      });
      if (!r.ok) throw new Error(`listar ${bucket}/${prefixo}: HTTP ${r.status} ${await r.text()}`);
      return r.json();
    });
    itens.push(...pagina);
    if (pagina.length < 1000) return itens;
  }
}

/** Todos os arquivos do bucket (percorre as pastas). */
async function arquivosDo(bucket) {
  const arquivos = [];
  const pastas = [''];
  while (pastas.length) {
    const prefixo = pastas.shift();
    for (const item of await listar(bucket, prefixo)) {
      const caminho = prefixo ? `${prefixo}/${item.name}` : item.name;
      if (item.id == null) pastas.push(caminho);
      else if (item.name !== '.emptyFolderPlaceholder') arquivos.push({ caminho, bytes: Number(item.metadata?.size ?? 0) });
    }
  }
  return arquivos;
}

async function baixar(bucket, { caminho, bytes }) {
  const alvo = join(destino, bucket, ...caminho.split('/'));
  const atual = await stat(alvo).catch(() => null);
  if (atual && bytes > 0 && atual.size === bytes) return { baixado: false, bytes };
  const conteudo = await tentar(async () => {
    const r = await fetch(`${url}/storage/v1/object/authenticated/${bucket}/${caminho.split('/').map(encodeURIComponent).join('/')}`, {
      headers: cabecalhos,
    });
    if (!r.ok) throw new Error(`baixar ${bucket}/${caminho}: HTTP ${r.status}`);
    return Buffer.from(await r.arrayBuffer());
  });
  await mkdir(dirname(alvo), { recursive: true });
  await writeFile(alvo, conteudo);
  return { baixado: true, bytes: conteudo.length };
}

const linhas = ['bucket,caminho,bytes'];
const falhas = [];
let totalBytes = 0;
for (const bucket of BUCKETS) {
  let arquivos;
  try {
    arquivos = await arquivosDo(bucket);
  } catch (e) {
    console.error(`! ${bucket}: ${e.message}`);
    falhas.push(`${bucket} (listagem)`);
    continue;
  }
  let feitos = 0;
  let novos = 0;
  let bytesBucket = 0;
  const fila = [...arquivos];
  await Promise.all(
    Array.from({ length: PARALELO }, async () => {
      for (let a = fila.shift(); a; a = fila.shift()) {
        try {
          const r = await baixar(bucket, a);
          if (r.baixado) novos++;
          bytesBucket += r.bytes;
          linhas.push(`${bucket},"${a.caminho.replaceAll('"', '""')}",${r.bytes}`);
        } catch (e) {
          falhas.push(`${bucket}/${a.caminho}`);
          console.error(`! ${e.message}`);
        }
        if (++feitos % 200 === 0) console.log(`  ${bucket}: ${feitos}/${arquivos.length}`);
      }
    }),
  );
  totalBytes += bytesBucket;
  console.log(`✓ ${bucket}: ${arquivos.length} arquivo(s), ${novos} baixado(s) agora, ${(bytesBucket / 1048576).toFixed(1)} MB`);
}

await mkdir(destino, { recursive: true });
await writeFile(join(destino, 'indice-arquivos.csv'), `${linhas.join('\n')}\n`);
console.log(`Total: ${linhas.length - 1} arquivo(s), ${(totalBytes / 1048576).toFixed(1)} MB em ${destino}`);
if (falhas.length) {
  await writeFile(join(destino, 'falhas.txt'), `${falhas.join('\n')}\n`);
  console.error(`${falhas.length} falha(s): veja ${join(destino, 'falhas.txt')} e rode de novo (o que já baixou é pulado).`);
  process.exit(1);
}
