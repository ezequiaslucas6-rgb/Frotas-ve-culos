import Link from 'next/link';
import { ArrowRight, CircleCheck, TriangleAlert } from 'lucide-react';
import { Card, CardTitle } from '@/components/ui/card';
import { PRAZO_DIARIO, type resumoDiario } from '@/lib/checklist/cobranca';
import { cn } from '@/lib/utils';
import { formatPlaca } from '@/lib/validators/documentos';

const MAX_PLACAS = 12;

/** Quadro "Checklist diário": quem fez hoje (até 08:30) e quem espera a decisão do supervisor. */
export function CobrancaChecklists({
  resumo,
  foraDaCobranca,
  diarioADecidir,
  className,
}: {
  resumo: ReturnType<typeof resumoDiario<{ id: string; placa: string; diaria: Parameters<typeof resumoDiario>[0][number]['diaria'] }>>;
  /** veículos parados por avaria (aguardando conserto) */
  foraDaCobranca: number;
  /** sem checklist diário depois das 08:30 e sem decisão do supervisor */
  diarioADecidir: number;
  className?: string;
}) {
  const pct = resumo.total ? Math.round((resumo.feitos / resumo.total) * 100) : 100;

  return (
    <Card className={cn('gap-4 px-6 py-6', className)}>
      <div className="flex flex-wrap items-baseline justify-between gap-x-3 gap-y-1">
        <CardTitle>Checklist diário</CardTitle>
        <Link href="/checklists/hoje" className="inline-flex items-center gap-1 text-xs font-semibold text-primary hover:underline">
          Checklist de hoje <ArrowRight className="size-3.5" />
        </Link>
      </div>
      {diarioADecidir > 0 ? (
        <Link href="/checklists/hoje" className="flex items-start gap-2 rounded-xl bg-warning/15 px-3 py-2.5 text-sm text-warning-text">
          <TriangleAlert className="mt-0.5 size-4 shrink-0" />
          <span>{diarioADecidir} sem checklist diário: decida se estão liberados hoje</span>
        </Link>
      ) : null}
      <section aria-label="Checklist diário de hoje" className="flex min-w-0 flex-col gap-2 rounded-xl bg-raised/50 p-3.5">
        <div className="flex items-baseline justify-between gap-2">
          <p className="font-semibold">Hoje</p>
          <span className="text-right text-xs text-muted-foreground">até {PRAZO_DIARIO}</span>
        </div>
        <p className="text-2xl font-bold tracking-tight">
          {resumo.feitos}
          <span className="text-sm font-normal text-muted-foreground"> de {resumo.total} feitos</span>
        </p>
        {resumo.folga > 0 ? <p className="text-xs text-muted-foreground">{resumo.folga} de folga hoje: não cobrado</p> : null}
        <div className="h-1.5 overflow-hidden rounded-full bg-raised" role="progressbar" aria-valuenow={pct} aria-valuemin={0} aria-valuemax={100} aria-label={`Checklist diário: ${pct}% feitos`}>
          <div className={cn('h-full rounded-full', pct === 100 ? 'bg-success' : 'bg-icone')} style={{ width: `${pct}%` }} />
        </div>
        {resumo.pendentes.length === 0 ? (
          <p className="flex items-center gap-1.5 text-xs font-medium text-success-text">
            <CircleCheck className="size-4" /> Todos em dia
          </p>
        ) : (
          <ul className="flex flex-wrap gap-1.5" aria-label="Pendentes no diário">
            {resumo.pendentes.slice(0, MAX_PLACAS).map((v) => (
              <li key={v.id}>
                <Link
                  href={`/checklists/novo?veiculo=${v.id}&tipo=diario`}
                  className="inline-block rounded-full border border-border bg-card px-2.5 py-1 text-xs font-semibold transition-colors hover:border-primary hover:text-primary"
                >
                  {formatPlaca(v.placa)}
                </Link>
              </li>
            ))}
            {resumo.pendentes.length > MAX_PLACAS ? (
              <li className="px-1 py-1 text-xs text-muted-foreground">+{resumo.pendentes.length - MAX_PLACAS}</li>
            ) : null}
          </ul>
        )}
      </section>
      {foraDaCobranca > 0 ? (
        <p className="text-xs text-muted-foreground">{foraDaCobranca} veículo(s) parado(s) por avaria, aguardando conserto, fora da cobrança.</p>
      ) : null}
    </Card>
  );
}
