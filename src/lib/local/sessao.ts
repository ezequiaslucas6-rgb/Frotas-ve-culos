/**
 * MODO LOCAL: sessão de login própria, num cookie assinado (JWT HS256 com AUTH_SECRET).
 * Usa só Web Crypto, então roda tanto no proxy quanto nas páginas e rotas.
 *
 * Dura 400 dias e é renovada a cada uso (uma vez por dia): o motorista fica logado no
 * celular e recebe os lembretes do checklist, como no modo Supabase.
 */

export const COOKIE_SESSAO = 'frotas_sessao';
export const DURACAO_SESSAO_S = 400 * 24 * 60 * 60;
/** reemite o cookie quando ele tem mais de 1 dia (sessão "deslizante") */
export const RENOVAR_APOS_S = 24 * 60 * 60;

export interface Claims {
  sub: string;
  email: string | null;
  iat: number;
  exp: number;
}

const enc = new TextEncoder();

const b64url = (dados: ArrayBuffer | Uint8Array | string) => {
  const bytes = typeof dados === 'string' ? enc.encode(dados) : dados instanceof Uint8Array ? dados : new Uint8Array(dados);
  let bin = '';
  for (const b of bytes) bin += String.fromCharCode(b);
  return btoa(bin).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
};
const deB64url = (texto: string) => {
  const bin = atob(texto.replace(/-/g, '+').replace(/_/g, '/') + '='.repeat((4 - (texto.length % 4)) % 4));
  return Uint8Array.from(bin, (c) => c.charCodeAt(0));
};

let chave: Promise<CryptoKey> | null = null;
function chaveHmac(): Promise<CryptoKey> {
  const segredo = process.env.AUTH_SECRET;
  if (!segredo || segredo.length < 32) {
    throw new Error('AUTH_SECRET ausente ou curto (mínimo 32 caracteres). Gere com: openssl rand -hex 32');
  }
  chave ??= crypto.subtle.importKey('raw', enc.encode(segredo), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign', 'verify']);
  return chave;
}

/** Assina um texto qualquer (também usado nas URLs dos arquivos). */
export async function assinar(texto: string): Promise<string> {
  return b64url(await crypto.subtle.sign('HMAC', await chaveHmac(), enc.encode(texto)));
}

export async function conferirAssinatura(texto: string, assinatura: string): Promise<boolean> {
  try {
    return await crypto.subtle.verify('HMAC', await chaveHmac(), deB64url(assinatura), enc.encode(texto));
  } catch {
    return false;
  }
}

export async function criarToken(usuario: { id: string; email: string | null }, agora = Math.floor(Date.now() / 1000)): Promise<string> {
  const cabecalho = b64url(JSON.stringify({ alg: 'HS256', typ: 'JWT' }));
  const corpo = b64url(JSON.stringify({ sub: usuario.id, email: usuario.email, iat: agora, exp: agora + DURACAO_SESSAO_S }));
  return `${cabecalho}.${corpo}.${await assinar(`${cabecalho}.${corpo}`)}`;
}

export async function lerToken(token: string | null | undefined): Promise<Claims | null> {
  if (!token) return null;
  const partes = token.split('.');
  if (partes.length !== 3) return null;
  const [cabecalho, corpo, assinatura] = partes as [string, string, string];
  if (!(await conferirAssinatura(`${cabecalho}.${corpo}`, assinatura))) return null;
  try {
    const claims = JSON.parse(new TextDecoder().decode(deB64url(corpo))) as Claims;
    if (typeof claims.sub !== 'string' || typeof claims.exp !== 'number' || claims.exp < Date.now() / 1000) return null;
    return claims;
  } catch {
    return null;
  }
}

export const opcoesCookie = (https: boolean) => ({
  httpOnly: true,
  sameSite: 'lax' as const,
  secure: https,
  path: '/',
  maxAge: DURACAO_SESSAO_S,
});
