import { describe, expect, it } from 'vitest';
import {
  descreverFolga,
  emFolga,
  feitoNoDia,
  folgaVigente,
  resumoDiario,
  sextaDaSemana,
  situacaoCobranca,
  situacaoDiaria,
} from './cobranca';

describe('checklist do dia por veículo', () => {
  const hoje = '2026-10-15';

  it('vale qualquer checklist enviado hoje (horário de Pimenta Bueno)', () => {
    const s = situacaoCobranca(
      ['A', 'B', 'C'],
      [
        { veiculo_id: 'A', data_envio: '2026-10-15T11:00:00Z' },
        // 03:30Z do dia 15 ainda é dia 14 em Pimenta Bueno (UTC−4): não vale como o de hoje
        { veiculo_id: 'B', data_envio: '2026-10-15T03:30:00Z' },
      ],
      hoje,
    );
    expect(s.get('A')).toBe(true);
    expect(s.get('B')).toBe(false);
    expect(s.get('C')).toBe(false);
  });

  it('feitoNoDia a partir do último checklist da view', () => {
    expect(feitoNoDia('2026-10-15T12:00:00Z', hoje)).toBe(true);
    expect(feitoNoDia('2026-10-14T12:00:00Z', hoje)).toBe(false);
    expect(feitoNoDia(null, hoje)).toBe(false);
  });

  it('resumo: feitos de total, pendentes e quem está de folga', () => {
    const r = resumoDiario([
      { id: 'A', diaria: 'feito' as const },
      { id: 'B', diaria: 'decidir' as const },
      { id: 'C', diaria: 'folga' as const },
      { id: 'D', diaria: 'liberado' as const },
    ]);
    expect(r.feitos).toBe(1);
    expect(r.total).toBe(3);
    expect(r.folga).toBe(1);
    expect(r.pendentes.map((v) => v.id)).toEqual(['B', 'D']);
  });
});

describe('diário com prazo às 08:30', () => {
  // 12:29Z = 08:29 em Pimenta Bueno; 12:31Z = 08:31
  it('antes das 08:30 aguarda; depois, o supervisor decide', () => {
    expect(situacaoDiaria(false, null, '2026-10-15T12:29:00Z')).toBe('aguardando');
    expect(situacaoDiaria(false, null, '2026-10-15T12:31:00Z')).toBe('decidir');
  });

  it('feito vale mais que a decisão; a decisão vale enquanto não fizer', () => {
    expect(situacaoDiaria(true, false, '2026-10-15T15:00:00Z')).toBe('feito');
    expect(situacaoDiaria(false, true, '2026-10-15T15:00:00Z')).toBe('liberado');
    expect(situacaoDiaria(false, false, '2026-10-15T09:00:00Z')).toBe('nao_liberado');
  });
});

describe('folga da semana (revezamento de plantão: sexta, sábado e domingo)', () => {
  // sexta 16/10, sábado 17/10, domingo 18/10, segunda 19/10
  const FOLGA = ['2026-10-16'];

  it('sextaDaSemana: a sexta da semana de segunda a domingo, em qualquer dia em que se aperte o botão', () => {
    expect(sextaDaSemana('2026-10-12')).toBe('2026-10-16'); // segunda
    expect(sextaDaSemana('2026-10-14')).toBe('2026-10-16'); // quarta
    expect(sextaDaSemana('2026-10-16')).toBe('2026-10-16'); // sexta
    expect(sextaDaSemana('2026-10-17')).toBe('2026-10-16'); // sábado
    expect(sextaDaSemana('2026-10-18')).toBe('2026-10-16'); // domingo
    expect(sextaDaSemana('2026-10-19')).toBe('2026-10-23'); // segunda: já é a semana seguinte
  });

  it('emFolga: sexta, sábado e domingo; na segunda ele volta sozinho', () => {
    expect(emFolga(FOLGA, '2026-10-15')).toBe(false); // quinta
    expect(emFolga(FOLGA, '2026-10-16')).toBe(true);
    expect(emFolga(FOLGA, '2026-10-17')).toBe(true);
    expect(emFolga(FOLGA, '2026-10-18')).toBe(true);
    expect(emFolga(FOLGA, '2026-10-19')).toBe(false); // segunda: voltou
    expect(emFolga([], '2026-10-16')).toBe(false);
    expect(emFolga(null, '2026-10-16')).toBe(false);
  });

  it('diário: no fim de semana de folga não há o que cobrar nem decidir; feito continua feito', () => {
    // sexta 12:31Z = 08:31 em Pimenta Bueno: sem folga seria "decidir"
    expect(situacaoDiaria(false, null, '2026-10-16T12:31:00Z')).toBe('decidir');
    expect(situacaoDiaria(false, null, '2026-10-16T12:31:00Z', FOLGA)).toBe('folga');
    expect(situacaoDiaria(false, false, '2026-10-17T12:31:00Z', FOLGA)).toBe('folga'); // decisão antiga não prende
    expect(situacaoDiaria(true, null, '2026-10-17T12:31:00Z', FOLGA)).toBe('feito');
    // segunda: o motorista voltou (sem ninguém desmarcar)
    expect(situacaoDiaria(false, null, '2026-10-19T12:31:00Z', FOLGA)).toBe('decidir');
    expect(situacaoDiaria(false, null, '2026-10-19T12:29:00Z', FOLGA)).toBe('aguardando');
  });

  it('diário: o dia vale no horário de Pimenta Bueno (domingo 23:00 lá ainda é folga; segunda 01:00 não)', () => {
    expect(situacaoDiaria(false, null, '2026-10-19T03:00:00Z', FOLGA)).toBe('folga'); // dom 23:00 em Porto Velho
    expect(situacaoDiaria(false, null, '2026-10-19T05:00:00Z', FOLGA)).not.toBe('folga'); // seg 01:00
  });

  it('descreverFolga mostra os dias exatos; folgaVigente é a em andamento ou a próxima', () => {
    expect(descreverFolga('2026-10-16')).toBe('sex 16/10 a dom 18/10');
    const folgas = ['2026-10-09', '2026-10-16'];
    expect(folgaVigente(folgas, '2026-10-12')).toBe('2026-10-16'); // segunda: a desta semana
    expect(folgaVigente(folgas, '2026-10-18')).toBe('2026-10-16'); // domingo: ainda em andamento
    expect(folgaVigente(folgas, '2026-10-19')).toBeNull(); // segunda: acabou
    expect(folgaVigente(null, '2026-10-12')).toBeNull();
  });
});
