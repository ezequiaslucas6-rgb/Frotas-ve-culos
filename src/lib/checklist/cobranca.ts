/**
 * Cobrança do checklist, no horário de Pimenta Bueno/RO. Só existe o checklist DIÁRIO (o semanal
 * e o mensal foram retirados; os já feitos continuam no histórico e contam como o checklist do dia
 * em que foram feitos):
 *
 *  - Até as 08:30 (PRAZO_DIARIO) o motorista faz o do dia; depois disso o supervisor vê quem não
 *    fez e decide, veículo a veículo, se está liberado para uso hoje. "Não liberado" vale até o
 *    veículo fazer o checklist do dia.
 *  - FOLGA da semana do motorista (sexta, sábado e domingo, no revezamento de plantão): o veículo
 *    dele não gera checklist pendente nesses dias. A folga acaba sozinha no domingo.
 *
 * Funções puras (sem I/O).
 */
import { addDays, diaDaSemana, horaLocal, toISODate } from '@/lib/dates';

/** Prazo do checklist diário (hora local): depois disso o supervisor decide a liberação. */
export const PRAZO_DIARIO = '08:30';
/** Hora do lembrete do motorista no app. */
export const LEMBRETE_MOTORISTA = '08:00';

/**
 * Folga da semana do motorista (revezamento de plantão): o supervisor toca em "Folga da semana" e o
 * motorista fica de folga na SEXTA, no SÁBADO e no DOMINGO daquela semana (semana de segunda a
 * domingo). Cada folga é guardada pela data da sexta-feira que a abre e acaba sozinha no domingo:
 * na segunda o motorista volta, sem ninguém precisar desmarcar.
 */
export type Folgas = readonly string[] | null | undefined;

/** Sexta-feira da semana de `dia` (semana de segunda a domingo): o início do fim de semana de folga. */
export const sextaDaSemana = (dia: string) => addDays(dia, 4 - ((diaDaSemana(dia) + 6) % 7));

/** Último dia (domingo) da folga que começa na sexta `sexta`. */
export const domingoDaFolga = (sexta: string) => addDays(sexta, 2);

/** O motorista está de folga em `dia` (YYYY-MM-DD)? Vale a sexta, o sábado e o domingo de cada folga marcada. */
export const emFolga = (folgas: Folgas, dia: string) => Boolean(folgas?.some((sexta) => dia >= sexta && dia <= domingoDaFolga(sexta)));

const SEM = ['dom', 'seg', 'ter', 'qua', 'qui', 'sex', 'sáb'] as const;
const curto = (dia: string) => `${SEM[diaDaSemana(dia)]} ${dia.slice(8, 10)}/${dia.slice(5, 7)}`;

/** "sex 24/10 a dom 26/10": os dias exatos da folga que começa na sexta `sexta`. */
export const descreverFolga = (sexta: string) => `${curto(sexta)} a ${curto(domingoDaFolga(sexta))}`;

/** A folga em andamento ou a próxima (a que o motorista tem agora ou ainda vai ter), se houver. */
export const folgaVigente = (folgas: Folgas, hoje: string): string | null =>
  [...(folgas ?? [])].filter((sexta) => domingoDaFolga(sexta) >= hoje).sort()[0] ?? null;

/** O checklist de `instante` vale como o de `hoje`? (qualquer tipo conta, inclusive os semanais/mensais antigos) */
export const feitoNoDia = (instante: string | null | undefined, hoje: string = toISODate()) => Boolean(instante && toISODate(instante) === hoje);

/** Para cada veículo: true = já fez o checklist hoje; false = pendente. */
export function situacaoCobranca(
  veiculoIds: readonly string[],
  checklists: ReadonlyArray<{ veiculo_id: string; data_envio: string }>,
  hoje: string = toISODate(),
): Map<string, boolean> {
  const feitos = new Map(veiculoIds.map((id) => [id, false]));
  for (const c of checklists) if (feitos.has(c.veiculo_id) && feitoNoDia(c.data_envio, hoje)) feitos.set(c.veiculo_id, true);
  return feitos;
}

/**
 * Diário de um veículo:
 *   feito        -> fez hoje
 *   folga        -> o motorista está de folga hoje: nada a cobrar
 *   aguardando   -> ainda não fez e não passou das 08:30
 *   decidir      -> passou das 08:30 sem checklist e sem decisão do supervisor
 *   liberado     -> sem checklist, liberado pelo supervisor
 *   nao_liberado -> sem checklist, NÃO liberado pelo supervisor (até fazer o checklist)
 */
export type SituacaoDiaria = 'feito' | 'folga' | 'aguardando' | 'decidir' | 'liberado' | 'nao_liberado';

export function situacaoDiaria(
  feito: boolean,
  decisao: boolean | null | undefined,
  agora: Date | string | number = new Date(),
  folgas?: Folgas,
): SituacaoDiaria {
  if (feito) return 'feito';
  if (emFolga(folgas, toISODate(agora))) return 'folga';
  if (decisao === true) return 'liberado';
  if (decisao === false) return 'nao_liberado';
  return horaLocal(agora) < PRAZO_DIARIO ? 'aguardando' : 'decidir';
}

/**
 * Resumo do dia: quantos fizeram e quais estão pendentes. Veículo com o motorista de folga não entra
 * no total nem nos pendentes e é contado em `folga`.
 */
export function resumoDiario<V extends { id: string; diaria: SituacaoDiaria }>(veiculos: readonly V[]) {
  const cobrados = veiculos.filter((v) => v.diaria !== 'folga');
  const pendentes = cobrados.filter((v) => v.diaria !== 'feito');
  return { feitos: cobrados.length - pendentes.length, total: cobrados.length, pendentes, folga: veiculos.length - cobrados.length };
}
