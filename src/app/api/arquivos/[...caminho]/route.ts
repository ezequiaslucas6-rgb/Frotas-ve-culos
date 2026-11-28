import { readFile, stat } from 'node:fs/promises';
import { NextResponse, type NextRequest } from 'next/server';
import { caminhoNoDisco, conferirUrl, enviarArquivo, tipoPorNome } from '@/lib/local/arquivos';
import { contextoDaRequisicao } from '@/lib/local/contexto';
import { modoLocal } from '@/lib/local/modo';

/**
 * MODO LOCAL: arquivos (fotos, CNH, cupons) guardados na pasta do servidor.
 *   GET  /api/arquivos/<bucket>/<caminho>?exp=..&sig=..  entrega o arquivo (URL assinada, expira)
 *   POST /api/arquivos/<bucket>/<caminho>                 envia (login + regras de acesso do banco)
 */
export const dynamic = 'force-dynamic';

const MAX_BYTES = 12 * 1024 * 1024;

const separar = (partes: string[]) => {
  const [bucket, ...resto] = partes.map((p) => decodeURIComponent(p));
  return { bucket: bucket ?? '', nome: resto.join('/') };
};

const naoEncontrado = () => NextResponse.json({ statusCode: '404', error: 'not_found', message: 'Object not found' }, { status: 404 });

export async function GET(req: NextRequest, { params }: { params: Promise<{ caminho: string[] }> }) {
  if (!modoLocal()) return naoEncontrado();
  const { bucket, nome } = separar((await params).caminho);
  const alvo = caminhoNoDisco(bucket, nome);
  const { searchParams } = req.nextUrl;
  if (!alvo || !(await conferirUrl(bucket, nome, searchParams.get('exp'), searchParams.get('sig')))) {
    return NextResponse.json({ statusCode: '400', error: 'InvalidSignature', message: 'Link inválido ou vencido' }, { status: 400 });
  }
  try {
    const info = await stat(/*turbopackIgnore: true*/ alvo);
    const resta = Math.max(0, Number(searchParams.get('exp')) - Math.floor(Date.now() / 1000));
    return new NextResponse(new Uint8Array(await readFile(/*turbopackIgnore: true*/ alvo)), {
      headers: {
        'Content-Type': tipoPorNome(nome),
        'Content-Length': String(info.size),
        // o nome do arquivo nunca é reaproveitado com outro conteúdo: o navegador pode guardar
        'Cache-Control': `private, max-age=${resta}`,
        'X-Content-Type-Options': 'nosniff',
      },
    });
  } catch {
    return naoEncontrado();
  }
}

export async function POST(req: NextRequest, { params }: { params: Promise<{ caminho: string[] }> }) {
  if (!modoLocal()) return naoEncontrado();
  const ctx = await contextoDaRequisicao();
  if (!ctx.uid) return NextResponse.json({ statusCode: '401', error: 'Unauthorized', message: 'Faça login novamente.' }, { status: 401 });
  const { bucket, nome } = separar((await params).caminho);
  const tamanho = Number(req.headers.get('content-length') ?? 0);
  if (tamanho > MAX_BYTES) return NextResponse.json({ statusCode: '413', error: 'Payload too large', message: 'Arquivo grande demais' }, { status: 413 });
  const corpo = Buffer.from(await req.arrayBuffer());
  if (corpo.length > MAX_BYTES) return NextResponse.json({ statusCode: '413', error: 'Payload too large', message: 'Arquivo grande demais' }, { status: 413 });

  const { data, error } = await enviarArquivo(ctx, bucket, nome, corpo, {
    contentType: req.headers.get('content-type') ?? undefined,
    upsert: req.headers.get('x-upsert') === 'true',
  });
  if (error) return NextResponse.json({ statusCode: error.statusCode, error: error.error, message: error.message }, { status: error.status });
  return NextResponse.json(data);
}
