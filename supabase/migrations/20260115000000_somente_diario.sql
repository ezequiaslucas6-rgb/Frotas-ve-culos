-- =============================================================================
-- Só o checklist DIÁRIO.
--
-- O semanal e o mensal foram retirados da rotina: não são mais cobrados, não bloqueiam o
-- veículo e não podem mais ser feitos. Os já enviados continuam no histórico (o enum
-- checklist_tipo e as colunas ultimo_semanal_em/ultimo_mensal_em da view ficam, sem uso).
--
--  * apaga os modelos (fotos exigidas) do semanal e do mensal
--  * novos checklists e modelos só do tipo 'diario' (trigger no INSERT: não mexe nos antigos)
-- =============================================================================

delete from public.checklist_modelo where tipo <> 'diario';

create or replace function public.somente_checklist_diario()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.tipo is distinct from 'diario'::public.checklist_tipo then
    raise exception 'Só o checklist diário está em uso (o semanal e o mensal foram retirados).'
      using errcode = 'check_violation';
  end if;
  return new;
end;
$$;

drop trigger if exists checklists_somente_diario on public.checklists;
create trigger checklists_somente_diario
  before insert on public.checklists
  for each row execute function public.somente_checklist_diario();

drop trigger if exists checklist_modelo_somente_diario on public.checklist_modelo;
create trigger checklist_modelo_somente_diario
  before insert on public.checklist_modelo
  for each row execute function public.somente_checklist_diario();
