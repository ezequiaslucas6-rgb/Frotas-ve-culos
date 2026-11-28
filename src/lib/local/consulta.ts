import 'server-only';
import { comContexto, erroBanco, lerEstrutura, type ChaveEstrangeira, type Contexto, type ErroBanco } from './banco';

/**
 * Consultas no MODO LOCAL com a mesma "cara" do supabase-js (`.from('t').select().eq()...`),
 * traduzidas para SQL e executadas direto no PostgreSQL. Assim as telas e ações do sistema não
 * mudam: só o cliente por trás delas.
 *
 * Cobre o que o sistema usa da API do Supabase (PostgREST): select com colunas e relações
 * ("veiculos(placa)", "checklist_fotos(...)"), filtros (eq, neq, gt, gte, lt, lte, like, ilike,
 * is, in, contains, not, or, filter, match), order, limit, range, count, single/maybeSingle,
 * insert, update, upsert, delete e rpc. O resultado sai em JSON pelo próprio Postgres, com os
 * mesmos formatos de data/número que o Supabase devolve.
 */

export interface Resposta<T = unknown> {
  data: T | null;
  error: ErroBanco | null;
  count: number | null;
  status: number;
  statusText: string;
}

const IDENT = /^[A-Za-z_][A-Za-z0-9_]*$/;
const q = (nome: string) => {
  if (!IDENT.test(nome)) throw new Error(`Identificador inválido: ${nome}`);
  return `"${nome}"`;
};

class Parametros {
  valores: unknown[] = [];
  add(v: unknown): string {
    this.valores.push(v);
    return `$${this.valores.length}`;
  }
}

/* ------------------------------------------------------------------ select ("a, b, rel(c, d)") */

interface ItemSelect {
  tipo: 'coluna' | 'tudo' | 'relacao';
  nome: string;
  alias: string;
  cast?: string;
  dica?: string;
  filhos?: ItemSelect[];
}

function dividirTopo(texto: string, sep = ','): string[] {
  const partes: string[] = [];
  let nivel = 0;
  let atual = '';
  let aspas = false;
  for (const ch of texto) {
    if (ch === '"') aspas = !aspas;
    if (!aspas && ch === '(') nivel++;
    if (!aspas && ch === ')') nivel--;
    if (!aspas && nivel === 0 && ch === sep) {
      partes.push(atual);
      atual = '';
    } else atual += ch;
  }
  if (atual.trim()) partes.push(atual);
  return partes.map((p) => p.trim()).filter(Boolean);
}

function lerSelect(texto: string): ItemSelect[] {
  return dividirTopo(texto.replace(/\s+/g, ' ')).map((parte): ItemSelect => {
    if (parte === '*') return { tipo: 'tudo', nome: '*', alias: '*' };
    const rel = parte.match(/^(?:([A-Za-z_][\w]*):)?([A-Za-z_][\w]*)(?:!([A-Za-z_][\w]*))?\s*\((.*)\)$/s);
    if (rel) {
      const [, alias, nome, dica, dentro] = rel;
      return { tipo: 'relacao', nome: nome!, alias: alias ?? nome!, dica, filhos: lerSelect(dentro!) };
    }
    const col = parte.match(/^(?:([A-Za-z_][\w]*):)?([A-Za-z_][\w]*)(?:::([A-Za-z_][\w ]*))?$/);
    if (!col) throw new Error(`Coluna inválida no select: ${parte}`);
    const [, alias, nome, cast] = col;
    return { tipo: 'coluna', nome: nome!, alias: alias ?? nome!, cast };
  });
}

let seqAlias = 0;
const novoAlias = () => `_t${(seqAlias = (seqAlias + 1) % 1_000_000)}`;

/** Lista de colunas SQL para `tabela` (com o alias `a`), resolvendo relações pelas chaves estrangeiras. */
function montarColunas(itens: ItemSelect[], tabela: string, a: string, fks: ChaveEstrangeira[]): string {
  return itens
    .map((it) => {
      if (it.tipo === 'tudo') return `${a}.*`;
      if (it.tipo === 'coluna') return `${a}.${q(it.nome)}${it.cast ? `::${it.cast}` : ''} as ${q(it.alias)}`;
      // relação: para-um (a FK está nesta tabela) ou para-muitos (a FK está na outra)
      const candidatas = fks.filter(
        (f) =>
          (!it.dica || f.nome === it.dica) &&
          ((f.origem === tabela && f.destino === it.nome) || (f.origem === it.nome && f.destino === tabela)),
      );
      const paraUm = candidatas.filter((f) => f.origem === tabela);
      const fk = paraUm.length === 1 ? paraUm[0]! : candidatas.length === 1 ? candidatas[0]! : null;
      if (!fk) {
        throw new Error(
          candidatas.length
            ? `Mais de uma relação entre ${tabela} e ${it.nome}: use ${it.nome}!<nome_da_fk>(...)`
            : `Sem relação entre ${tabela} e ${it.nome}`,
        );
      }
      const b = novoAlias();
      const colunas = montarColunas(it.filhos ?? [], it.nome, b, fks);
      if (fk.origem === tabela) {
        const on = fk.colunasOrigem.map((c, i) => `${b}.${q(fk.colunasDestino[i]!)} = ${a}.${q(c)}`).join(' and ');
        return `(select row_to_json(_x) from (select ${colunas} from public.${q(it.nome)} ${b} where ${on} limit 1) _x) as ${q(it.alias)}`;
      }
      const on = fk.colunasOrigem.map((c, i) => `${b}.${q(c)} = ${a}.${q(fk.colunasDestino[i]!)}`).join(' and ');
      return `coalesce((select json_agg(_x) from (select ${colunas} from public.${q(it.nome)} ${b} where ${on}) _x), '[]'::json) as ${q(it.alias)}`;
    })
    .join(', ');
}

/* ------------------------------------------------------------------ filtros */

type Filtro = (a: string, p: Parametros) => string;

const OPERADORES: Record<string, string> = { eq: '=', neq: '<>', gt: '>', gte: '>=', lt: '<', lte: '<=', like: 'like', ilike: 'ilike' };

function valorJson(v: unknown) {
  return v !== null && typeof v === 'object' && !Array.isArray(v) ? JSON.stringify(v) : v;
}

/** Um filtro no formato do PostgREST: coluna, operador ("eq", "not.eq", "in"...) e valor (texto do `or`/`filter` ou valor JS). */
function filtro(coluna: string, op: string, valor: unknown, deTexto: boolean): Filtro {
  let negar = false;
  if (op.startsWith('not.')) {
    negar = true;
    op = op.slice(4);
  }
  const envolver = (sql: string) => (negar ? `not (${sql})` : sql);
  return (a, p) => {
    const col = `${a}.${q(coluna)}`;
    if (op === 'is') {
      const v = String(valor).toLowerCase();
      const alvo = v === 'null' ? 'null' : v === 'true' ? 'true' : v === 'false' ? 'false' : v === 'unknown' ? 'unknown' : null;
      if (!alvo) throw new Error(`Valor inválido para is: ${valor}`);
      return envolver(`${col} is ${alvo}`);
    }
    if (op === 'in') {
      let lista: unknown[];
      if (Array.isArray(valor)) lista = valor;
      else {
        const t = String(valor).trim().replace(/^\(/, '').replace(/\)$/, '');
        lista = t ? dividirTopo(t).map((x) => x.replace(/^"(.*)"$/, '$1')) : [];
      }
      return envolver(`${col} = any(${p.add(lista)})`);
    }
    if (op === 'cs' || op === 'cd' || op === 'ov') {
      const sinal = op === 'cs' ? '@>' : op === 'cd' ? '<@' : '&&';
      return envolver(`${col} ${sinal} ${p.add(Array.isArray(valor) ? valor : valorJson(valor))}`);
    }
    const sinal = OPERADORES[op];
    if (!sinal) throw new Error(`Operador não suportado: ${op}`);
    let v = valor;
    if ((op === 'like' || op === 'ilike') && typeof v === 'string') v = v.replaceAll('*', '%');
    if (deTexto && typeof v === 'string') v = v.replace(/^"(.*)"$/, '$1');
    return envolver(`${col} ${sinal} ${p.add(v)}`);
  };
}

/** Lê o texto do `.or()` do PostgREST: "a.eq.1,b.ilike.%x%,and(c.gt.2,d.is.null)". */
function lerOu(texto: string, juncao: 'or' | 'and'): Filtro {
  const partes = dividirTopo(texto).map((parte): Filtro => {
    const grupo = parte.match(/^(not\.)?(and|or)\((.*)\)$/s);
    if (grupo) {
      const f = lerOu(grupo[3]!, grupo[2] as 'or' | 'and');
      return grupo[1] ? (a, p) => `not (${f(a, p)})` : f;
    }
    const m = parte.match(/^([A-Za-z_]\w*)\.((?:not\.)?[a-z]+)\.(.*)$/s);
    if (!m) throw new Error(`Filtro inválido: ${parte}`);
    return filtro(m[1]!, m[2]!, m[3]!, true);
  });
  return (a, p) => `(${partes.map((f) => f(a, p)).join(` ${juncao} `)})`;
}

/* ------------------------------------------------------------------ construtor */

type Operacao = 'select' | 'insert' | 'update' | 'upsert' | 'delete';

export class ConsultaLocal<T = unknown> implements PromiseLike<Resposta<T>> {
  private op: Operacao = 'select';
  private colunas = '*';
  private retornar = false;
  private contar: 'exact' | null = null;
  private soCabecalho = false;
  private filtros: Filtro[] = [];
  private ordem: string[] = [];
  private limite: number | null = null;
  private deslocamento: number | null = null;
  private unico: 'single' | 'maybe' | null = null;
  private valores: Record<string, unknown>[] = [];
  private conflito: string | null = null;
  private ignorarDuplicados = false;

  constructor(
    private ctx: Contexto,
    private tabela: string,
  ) {
    q(tabela);
  }

  select(colunas = '*', opts: { count?: 'exact' | 'planned' | 'estimated'; head?: boolean } = {}) {
    if (this.op === 'select') {
      this.colunas = colunas;
      if (opts.count) this.contar = 'exact';
      this.soCabecalho = Boolean(opts.head);
    } else {
      this.retornar = true;
      this.colunas = colunas;
    }
    return this;
  }

  insert(valores: Record<string, unknown> | Record<string, unknown>[], opts: { count?: 'exact' } = {}) {
    this.op = 'insert';
    this.valores = Array.isArray(valores) ? valores : [valores];
    if (opts.count) this.contar = 'exact';
    return this;
  }

  upsert(
    valores: Record<string, unknown> | Record<string, unknown>[],
    opts: { onConflict?: string; ignoreDuplicates?: boolean; count?: 'exact' } = {},
  ) {
    this.op = 'upsert';
    this.valores = Array.isArray(valores) ? valores : [valores];
    this.conflito = opts.onConflict ?? null;
    this.ignorarDuplicados = Boolean(opts.ignoreDuplicates);
    if (opts.count) this.contar = 'exact';
    return this;
  }

  update(valores: Record<string, unknown>, opts: { count?: 'exact' } = {}) {
    this.op = 'update';
    this.valores = [valores];
    if (opts.count) this.contar = 'exact';
    return this;
  }

  delete(opts: { count?: 'exact' } = {}) {
    this.op = 'delete';
    if (opts.count) this.contar = 'exact';
    return this;
  }

  private onde(f: Filtro) {
    this.filtros.push(f);
    return this;
  }
  eq(c: string, v: unknown) { return this.onde(filtro(c, 'eq', v, false)); }
  neq(c: string, v: unknown) { return this.onde(filtro(c, 'neq', v, false)); }
  gt(c: string, v: unknown) { return this.onde(filtro(c, 'gt', v, false)); }
  gte(c: string, v: unknown) { return this.onde(filtro(c, 'gte', v, false)); }
  lt(c: string, v: unknown) { return this.onde(filtro(c, 'lt', v, false)); }
  lte(c: string, v: unknown) { return this.onde(filtro(c, 'lte', v, false)); }
  like(c: string, v: string) { return this.onde(filtro(c, 'like', v, false)); }
  ilike(c: string, v: string) { return this.onde(filtro(c, 'ilike', v, false)); }
  is(c: string, v: null | boolean) { return this.onde(filtro(c, 'is', v, false)); }
  in(c: string, v: readonly unknown[]) { return this.onde(filtro(c, 'in', [...v], false)); }
  contains(c: string, v: unknown) { return this.onde(filtro(c, 'cs', v, false)); }
  containedBy(c: string, v: unknown) { return this.onde(filtro(c, 'cd', v, false)); }
  overlaps(c: string, v: unknown) { return this.onde(filtro(c, 'ov', v, false)); }
  not(c: string, op: string, v: unknown) { return this.onde(filtro(c, `not.${op}`, v, typeof v === 'string')); }
  filter(c: string, op: string, v: unknown) { return this.onde(filtro(c, op, v, typeof v === 'string')); }
  match(obj: Record<string, unknown>) {
    for (const [c, v] of Object.entries(obj)) this.eq(c, v);
    return this;
  }
  or(texto: string) { return this.onde(lerOu(texto, 'or')); }

  order(coluna: string, opts: { ascending?: boolean; nullsFirst?: boolean } = {}) {
    const asc = opts.ascending ?? true;
    const nulls = opts.nullsFirst === undefined ? '' : opts.nullsFirst ? ' nulls first' : ' nulls last';
    this.ordem.push(`${q(coluna)} ${asc ? 'asc' : 'desc'}${nulls}`);
    return this;
  }
  limit(n: number) {
    this.limite = n;
    return this;
  }
  range(de: number, ate: number) {
    this.deslocamento = de;
    this.limite = ate - de + 1;
    return this;
  }
  single() {
    this.unico = 'single';
    return this as unknown as ConsultaLocal<T extends (infer U)[] ? U : T>;
  }
  maybeSingle() {
    this.unico = 'maybe';
    return this as unknown as ConsultaLocal<(T extends (infer U)[] ? U : T) | null>;
  }
  abortSignal() {
    return this;
  }
  returns<U>() {
    return this as unknown as ConsultaLocal<U>;
  }
  throwOnError() {
    return this;
  }

  /* -------------------------------------------------------------- execução */

  then<R1 = Resposta<T>, R2 = never>(
    ok?: ((v: Resposta<T>) => R1 | PromiseLike<R1>) | null,
    falha?: ((e: unknown) => R2 | PromiseLike<R2>) | null,
  ): PromiseLike<R1 | R2> {
    return this.executar().then(ok, falha);
  }

  private where(a: string, p: Parametros) {
    return this.filtros.length ? ` where ${this.filtros.map((f) => f(a, p)).join(' and ')}` : '';
  }

  private async executar(): Promise<Resposta<T>> {
    try {
      const { fks } = await lerEstrutura();
      return await comContexto(this.ctx, async (c) => {
        const tabela = `public.${q(this.tabela)}`;
        const p = new Parametros();
        let linhas: unknown[] = [];
        let count: number | null = null;

        if (this.op === 'select') {
          const a = novoAlias();
          const where = this.where(a, p);
          if (this.contar) {
            const r = await c.query<{ n: string }>(`select count(*) as n from ${tabela} ${a}${where}`, p.valores);
            count = Number(r.rows[0]?.n ?? 0);
          }
          if (!this.soCabecalho) {
            const ordem = this.ordem.length ? ` order by ${this.ordem.map((o) => `${a}.${o}`).join(', ')}` : '';
            const lim = this.limite != null ? ` limit ${Math.max(0, Math.trunc(this.limite))}` : '';
            const off = this.deslocamento != null ? ` offset ${Math.max(0, Math.trunc(this.deslocamento))}` : '';
            const colunas = montarColunas(lerSelect(this.colunas), this.tabela, a, fks);
            const sql = `select coalesce(json_agg(_r), '[]'::json) as d from (select ${colunas} from ${tabela} ${a}${where}${ordem}${lim}${off}) _r`;
            linhas = (await c.query<{ d: unknown[] }>(sql, p.valores)).rows[0]?.d ?? [];
          }
        } else {
          let comando: string;
          const a = novoAlias();
          if (this.op === 'delete') {
            comando = `delete from ${tabela} ${a}${this.where(a, p)}`;
          } else if (this.op === 'update') {
            const chaves = Object.keys(this.valores[0] ?? {}).filter((k) => this.valores[0]![k] !== undefined);
            if (!chaves.length) throw new Error('update sem colunas');
            const json = p.add(JSON.stringify(this.valores[0]));
            const sets = chaves.map((k) => `${q(k)} = _v.${q(k)}`).join(', ');
            comando = `update ${tabela} ${a} set ${sets} from json_populate_record(null::${tabela}, ${json}::json) _v${this.where(a, p)}`;
          } else {
            const chaves = [...new Set(this.valores.flatMap((v) => Object.keys(v).filter((k) => v[k] !== undefined)))];
            if (!chaves.length) throw new Error('insert sem colunas');
            const cols = chaves.map(q).join(', ');
            const json = p.add(JSON.stringify(this.valores));
            comando = `insert into ${tabela} as ${a} (${cols}) select ${cols} from json_populate_recordset(null::${tabela}, ${json}::json)`;
            if (this.op === 'upsert') {
              let alvo = this.conflito;
              if (!alvo) {
                const pk = await c.query<{ c: string }>(
                  `select a.attname::text as c from pg_index i join pg_attribute a on a.attrelid = i.indrelid and a.attnum = any(i.indkey)
                    where i.indrelid = $1::regclass and i.indisprimary`,
                  [`public.${this.tabela}`],
                );
                alvo = pk.rows.map((r) => r.c).join(',');
              }
              const colsConflito = alvo.split(',').map((s) => s.trim());
              const atualizar = chaves.filter((k) => !colsConflito.includes(k));
              comando +=
                this.ignorarDuplicados || !atualizar.length
                  ? ` on conflict (${colsConflito.map(q).join(', ')}) do nothing`
                  : ` on conflict (${colsConflito.map(q).join(', ')}) do update set ${atualizar.map((k) => `${q(k)} = excluded.${q(k)}`).join(', ')}`;
            }
          }
          if (this.retornar) {
            // devolve as linhas afetadas, com as colunas pedidas no .select() depois da escrita
            const b = novoAlias();
            const colunas = montarColunas(lerSelect(this.colunas), this.tabela, b, fks);
            const sql = `with ${b} as (${comando} returning ${a}.*) select coalesce(json_agg(_r), '[]'::json) as d, (select count(*) from ${b}) as n from (select ${colunas} from ${b}) _r`;
            const r = (await c.query<{ d: unknown[]; n: string }>(sql, p.valores)).rows[0];
            linhas = r?.d ?? [];
            if (this.contar) count = Number(r?.n ?? 0);
          } else {
            // sem .select(): como o "return=minimal" do Supabase (sem RETURNING)
            const r = await c.query(comando, p.valores);
            if (this.contar) count = r.rowCount ?? 0;
          }
        }

        if (this.unico) {
          if (linhas.length > 1 || (this.unico === 'single' && linhas.length === 0)) {
            return {
              data: null,
              error: {
                message: 'JSON object requested, multiple (or no) rows returned',
                code: 'PGRST116',
                details: `The result contains ${linhas.length} rows`,
                hint: null,
              },
              count,
              status: 406,
              statusText: 'Not Acceptable',
            };
          }
          return { data: (linhas[0] ?? null) as T, error: null, count, status: 200, statusText: 'OK' };
        }
        const data = this.op === 'select' ? (this.soCabecalho ? null : linhas) : this.retornar ? linhas : null;
        return { data: data as T, error: null, count, status: this.op === 'insert' ? 201 : 200, statusText: 'OK' };
      });
    } catch (e) {
      return { data: null, error: erroBanco(e), count: null, status: 400, statusText: 'Bad Request' };
    }
  }
}

/** `supabase.rpc('funcao', { p_x: ... })` no modo local. */
export async function rpcLocal<T = unknown>(ctx: Contexto, funcao: string, args: Record<string, unknown> = {}): Promise<Resposta<T>> {
  try {
    const { funcoes } = await lerEstrutura();
    const info = funcoes.get(funcao);
    if (!info) throw Object.assign(new Error(`Função public.${funcao} não encontrada`), { code: 'PGRST202' });
    return await comContexto(ctx, async (c) => {
      const p = new Parametros();
      const lista = Object.entries(args)
        .filter(([, v]) => v !== undefined)
        .map(([nome, v]) => {
          const tipo = info.tipos[nome] ?? '';
          const valor = /^jsonb?$/.test(tipo) && v !== null ? JSON.stringify(v) : v;
          return `${q(nome)} => ${p.add(valor)}${tipo ? `::${tipo}` : ''}`;
        })
        .join(', ');
      const chamada = `public.${q(funcao)}(${lista})`;
      const sql = info.retornaConjunto
        ? `select coalesce(json_agg(_r), '[]'::json) as d from ${chamada} _r`
        : `select to_json(${chamada}) as d`;
      const r = await c.query<{ d: unknown }>(sql, p.valores);
      return { data: (info.retornaVoid ? null : (r.rows[0]?.d ?? null)) as T, error: null, count: null, status: 200, statusText: 'OK' };
    });
  } catch (e) {
    return { data: null, error: erroBanco(e), count: null, status: 400, statusText: 'Bad Request' };
  }
}
