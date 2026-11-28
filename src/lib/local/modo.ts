/**
 * Qual banco o sistema usa:
 *  - MODO LOCAL: DATABASE_URL definida => PostgreSQL da empresa + login próprio + arquivos em pasta
 *  - senão: Supabase (NEXT_PUBLIC_SUPABASE_URL / chaves), como antes
 * Sem dependências: pode ser importado no proxy, nas páginas e no navegador.
 */
export const modoLocal = () => Boolean(process.env.DATABASE_URL);

/** No navegador: sem a URL do Supabase embutida no build, o app está no modo local. */
export const navegadorModoLocal = () => !process.env.NEXT_PUBLIC_SUPABASE_URL;

/** Cookie só por HTTPS? COOKIE_SEGURO=1/0 força; senão segue o proxy reverso (x-forwarded-proto). */
export const cookieSeguro = (proto: string | null | undefined) =>
  process.env.COOKIE_SEGURO ? process.env.COOKIE_SEGURO === '1' : proto === 'https';
