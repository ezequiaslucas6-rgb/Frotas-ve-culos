#!/usr/bin/env node
/**
 * Caminho A da migração (Supabase instalado no servidor da empresa): envia os arquivos baixados
 * pelo baixar-arquivos.mjs para o Storage NOVO, nos mesmos buckets e caminhos.
 *
 *   SUPABASE_URL=http://servidor:8000 SUPABASE_SERVICE_ROLE_KEY=... node enviar-arquivos.mjs ./arquivos
 *
 * Sem dependências (Node 18+). Pode rodar de novo: sobrescreve (x-upsert), não duplica.
 * Os buckets já existem no banco novo (as migrations criam os 5).
 */
import { readdir, readFile, writeFile } from 'node:fs/promises';
import { extname, join, relative, sep } from 'node:path';

const BUCKETS = ['checklists', 'veiculos', 'motoristas', 'abastecimentos', 'perfis'];
const TIPOS = { '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.png': 'image/png', '.webp': 'image/webp', '.pdf': 'application/pdf' };
const url = (process.env.SUPABASE_URL ?? process.env.NEXT_PUBLIC_SUPABASE_URL ?? '').replace(/\/+$/, '');
const chave = process.env.SUPABASE_SERVICE_ROLE_KEY ?? '';
const origem = process.argv[2] ?? './arquivos';
const PARALELO = 6;

if (!url || !chave) {
  console.error('Defina SUPABASE_URL e SUPABASE_SERVICE_ROLE_KEY (do Supabase NOVO).');
  process.exit(2);
}

async function* arquivos(pasta) {
  for (const e of await readdir(pasta, { withFileTypes: true }).catch(() => [])) {
    const p = join(pasta, e.name);
    if (e.isDirectory()) yield* arquivos(p);
    else yield p;
  }
}

const falhas = [];
let total = 0;
for (const bucket of BUCKETS) {
  const base = join(origem, bucket);
  const fila = [];
  for await (const f of arquivos(base)) fila.push(f);
  let enviados = 0;
  await Promise.all(
    Array.from({ length: PARALELO }, async () => {
      for (let f = fila.shift(); f; f = fila.shift()) {
        const caminho = relative(base, f).split(sep).join('/');
        try {
          for (let i = 1; ; i++) {
            const r = await fetch(`${url}/storage/v1/object/${bucket}/${caminho.split('/').map(encodeURIComponent).join('/')}`, {
              method: 'POST',
              headers: {
                apikey: chave,
                Authorization: `Bearer ${chave}`,
                'x-upsert': 'true',
                'Content-Type': TIPOS[extname(f).toLowerCase()] ?? 'application/octet-stream',
              },
              body: await readFile(f),
            });
            if (r.ok) break;
            if (i >= 4) throw new Error(`HTTP ${r.status} ${await r.text()}`);
            await new Promise((res) => setTimeout(res, 1000 * i * i));
          }
          enviados++;
        } catch (e) {
          falhas.push(`${bucket}/${caminho}: ${e.message}`);
        }
      }
    }),
  );
  total += enviados;
  console.log(`✓ ${bucket}: ${enviados} arquivo(s) enviado(s)`);
}
console.log(`Total: ${total} arquivo(s)`);
if (falhas.length) {
  await writeFile(join(origem, 'falhas-envio.txt'), `${falhas.join('\n')}\n`);
  console.error(`${falhas.length} falha(s): veja ${join(origem, 'falhas-envio.txt')} e rode de novo.`);
  process.exit(1);
}
