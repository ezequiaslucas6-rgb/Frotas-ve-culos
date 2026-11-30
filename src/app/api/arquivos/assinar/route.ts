import { NextResponse, type NextRequest } from 'next/server';
import { z } from 'zod';
import { storageLocal } from '@/lib/local/arquivos';
import { contextoDaRequisicao } from '@/lib/local/contexto';
import { modoLocal } from '@/lib/local/modo';

/** MODO LOCAL: URLs assinadas para o navegador (só dos arquivos que o usuário pode ver). */
export const dynamic = 'force-dynamic';

const corpoSchema = z.object({
  bucket: z.string().min(1).max(40),
  caminhos: z.array(z.string().min(1).max(512)).max(200),
  segundos: z.number().int().min(60).max(7 * 24 * 3600).default(3600),
});

export async function POST(req: NextRequest) {
  if (!modoLocal()) return NextResponse.json({ message: 'Indisponível' }, { status: 404 });
  const ctx = await contextoDaRequisicao();
  if (!ctx.uid) return NextResponse.json({ message: 'Faça login novamente.' }, { status: 401 });
  const corpo = corpoSchema.safeParse(await req.json().catch(() => null));
  if (!corpo.success) return NextResponse.json({ message: 'Pedido inválido' }, { status: 400 });
  const { data, error } = await storageLocal(ctx).from(corpo.data.bucket).createSignedUrls(corpo.data.caminhos, corpo.data.segundos);
  if (error) return NextResponse.json({ message: error.message }, { status: error.status });
  return NextResponse.json(data);
}
