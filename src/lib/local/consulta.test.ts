/**
 * Teste da camada de banco do MODO LOCAL contra um PostgreSQL de verdade.
 * Roda só com TEST_DATABASE_URL (um banco DESCARTÁVEL com 00-plataforma.sql + as migrations):
 *
 *   TEST_DATABASE_URL=postgresql://postgres@localhost:5432/frotas_teste npx vitest run src/lib/local
 *
 * Confere que as consultas do sistema dão o mesmo resultado que dariam no Supabase, incluindo
 * as regras de acesso (RLS) por filial.
 */
import { afterAll, beforeAll, describe, expect, it } from 'vitest';

const URL_TESTE = process.env.TEST_DATABASE_URL;
const ADMIN = '00000000-0000-4000-8000-00000000aa01';
const SUP = '00000000-0000-4000-8000-00000000bb01';
const F1 = '10000000-0000-4000-8000-0000000000f1';
const F2 = '10000000-0000-4000-8000-0000000000f2';

describe.skipIf(!URL_TESTE)('modo local: consultas no PostgreSQL', () => {
  type M = typeof import('./consulta');
  type B = typeof import('./banco');
  let c: M;
  let banco: B;
  const sistema = { papel: 'service_role' as const, uid: null };
  const sup = { papel: 'authenticated' as const, uid: SUP };
  const admin = { papel: 'authenticated' as const, uid: ADMIN };

  beforeAll(async () => {
    process.env.DATABASE_URL = URL_TESTE;
    banco = await import('./banco');
    c = await import('./consulta');
    await banco.comoSistema(async (db) => {
      await db.query(`delete from public.veiculos where placa like 'TT%'`);
      await db.query(`insert into public.filiais (id, nome_cidade, uf) values ($1, 'Teste A', 'RO'), ($2, 'Teste B', 'RO') on conflict do nothing`, [F1, F2]);
      await db.query(`insert into auth.users (id, email) values ($1, 'admin-t@x.com'), ($2, 'sup-t@x.com') on conflict do nothing`, [ADMIN, SUP]);
      await db.query(
        `insert into public.profiles (id, nome, role, filial_id) values ($1, 'Admin T', 'admin', null), ($2, 'Sup T', 'supervisor', $3) on conflict do nothing`,
        [ADMIN, SUP, F1],
      );
    });
  });

  afterAll(async () => {
    await banco?.comoSistema(async (db) => {
      await db.query(`delete from public.veiculos where placa like 'TT%'`);
      await db.query(`delete from auth.users where id in ($1, $2)`, [ADMIN, SUP]);
      await db.query(`delete from public.filiais where id in ($1, $2)`, [F1, F2]);
    });
  });

  it('insert com retorno, select com relação (filiais) e filtros', async () => {
    const ins = await new c.ConsultaLocal(admin, 'veiculos')
      .insert([
        { filial_id: F1, placa: 'TTA1A11', modelo: 'Strada', km_atual: 100 },
        { filial_id: F2, placa: 'TTB2B22', modelo: 'Gol', km_atual: 200 },
      ])
      .select('id, placa');
    expect(ins.error).toBeNull();
    expect(ins.data).toHaveLength(2);

    const r = await new c.ConsultaLocal(admin, 'veiculos')
      .select('placa, km_atual, filiais(nome_cidade, uf)', { count: 'exact' })
      .ilike('placa', 'TT%')
      .order('placa');
    expect(r.error).toBeNull();
    expect(r.count).toBe(2);
    expect(r.data).toEqual([
      { placa: 'TTA1A11', km_atual: 100, filiais: { nome_cidade: 'Teste A', uf: 'RO' } },
      { placa: 'TTB2B22', km_atual: 200, filiais: { nome_cidade: 'Teste B', uf: 'RO' } },
    ]);

    const ou = await new c.ConsultaLocal(admin, 'veiculos').select('placa').or('placa.eq.TTB2B22,modelo.ilike.%strad%').order('placa', { ascending: false });
    expect(ou.data).toEqual([{ placa: 'TTB2B22' }, { placa: 'TTA1A11' }]);
    const em = await new c.ConsultaLocal(admin, 'veiculos').select('placa').in('placa', ['TTA1A11']).is('motorista_id', null);
    expect(em.data).toEqual([{ placa: 'TTA1A11' }]);
  });

  it('RLS: o supervisor só vê e só altera a própria filial', async () => {
    const r = await new c.ConsultaLocal(sup, 'veiculos').select('placa').ilike('placa', 'TT%');
    expect(r.data).toEqual([{ placa: 'TTA1A11' }]);
    const up = await new c.ConsultaLocal(sup, 'veiculos').update({ modelo: 'X' }, { count: 'exact' }).eq('placa', 'TTB2B22');
    expect(up.error).toBeNull();
    expect(up.count).toBe(0);
    const ins = await new c.ConsultaLocal(sup, 'veiculos').insert({ filial_id: F2, placa: 'TTC3C33', km_atual: 1 });
    expect(ins.error?.code).toBe('42501');
  });

  it('single / maybeSingle, range, update e delete com contagem', async () => {
    const um = await new c.ConsultaLocal(admin, 'veiculos').select('placa').eq('placa', 'TTA1A11').single();
    expect(um.data).toEqual({ placa: 'TTA1A11' });
    const nenhum = await new c.ConsultaLocal(admin, 'veiculos').select('placa').eq('placa', 'NAOEXISTE').maybeSingle();
    expect(nenhum).toMatchObject({ data: null, error: null });
    const varios = await new c.ConsultaLocal(admin, 'veiculos').select('placa').ilike('placa', 'TT%').maybeSingle();
    expect(varios.error?.code).toBe('PGRST116');
    const pag = await new c.ConsultaLocal(admin, 'veiculos').select('placa', { count: 'exact' }).ilike('placa', 'TT%').order('placa').range(1, 1);
    expect(pag).toMatchObject({ count: 2, data: [{ placa: 'TTB2B22' }] });
    const up = await new c.ConsultaLocal(admin, 'veiculos').update({ km_atual: 150 }, { count: 'exact' }).eq('placa', 'TTA1A11');
    expect(up.count).toBe(1);
    const del = await new c.ConsultaLocal(admin, 'veiculos').delete({ count: 'exact' }).eq('placa', 'TTB2B22');
    expect(del).toMatchObject({ error: null, count: 1 });
  });

  it('erros do banco no formato do Supabase (código do Postgres)', async () => {
    const dup = await new c.ConsultaLocal(admin, 'veiculos').insert({ filial_id: F1, placa: 'TTA1A11', km_atual: 1 });
    expect(dup.error?.code).toBe('23505');
  });

  it('upsert com onConflict e ignoreDuplicates', async () => {
    const dia = '2026-01-01';
    const a = await new c.ConsultaLocal(sistema, 'push_disparos').upsert({ momento: '0800', dia, iniciado_em: new Date().toISOString() }, { onConflict: 'momento,dia', ignoreDuplicates: true }).select('momento');
    const b = await new c.ConsultaLocal(sistema, 'push_disparos').upsert({ momento: '0800', dia, iniciado_em: new Date().toISOString() }, { onConflict: 'momento,dia', ignoreDuplicates: true }).select('momento');
    expect(a.data).toHaveLength(1);
    expect(b.data).toHaveLength(0); // já existia: não faz nada (é o "trava" do envio diário)
    await new c.ConsultaLocal(sistema, 'push_disparos').delete().eq('dia', dia);
  });

  it('rpc: função do banco com a RLS do usuário', async () => {
    const r = await c.rpcLocal(sup, 'decidir_liberacao_diaria', { p_veiculo_id: '00000000-0000-4000-8000-000000000000', p_liberado: true, p_observacao: null });
    expect(r.error).not.toBeNull(); // veículo inexistente/fora da filial: recusado pelo banco
    expect(r.error?.message).toBeTruthy();
  });
});
