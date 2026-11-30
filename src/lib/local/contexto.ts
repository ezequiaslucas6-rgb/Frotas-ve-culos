import 'server-only';
import { cookies } from 'next/headers';
import type { Contexto } from './banco';
import { COOKIE_SESSAO, lerToken } from './sessao';

/** Usuário da requisição (cookie de sessão do modo local). */
export async function contextoDaRequisicao(): Promise<Contexto> {
  const claims = await lerToken((await cookies()).get(COOKIE_SESSAO)?.value);
  return { papel: claims ? 'authenticated' : 'anon', uid: claims?.sub ?? null, email: claims?.email ?? null };
}
