-- Linhas por tabela do Frotas (formato "tabela;linhas"), para conferir a exportação e a importação.
-- Só as tabelas do sistema (o projeto Supabase pode ter tabelas de outros sistemas).
select 'public.' || c.relname,
       (xpath('/row/n/text()', query_to_xml(format('select count(*) as n from public.%I', c.relname), false, true, '')))[1]::text
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
 where n.nspname = 'public' and c.relkind in ('r', 'p')
   and c.relname in ('abastecimentos', 'checklist_fotos', 'checklist_itens', 'checklist_modelo', 'checklist_rascunhos',
                     'checklists', 'filiais', 'liberacoes_diarias', 'manutencoes', 'motoristas', 'profiles',
                     'push_disparos', 'push_dispositivos', 'veiculo_bloqueios', 'veiculos')
 order by 1;
select 'auth.users', count(*)::text from auth.users where id in (select id from public.profiles);
select 'storage.objects', count(*)::text from storage.objects
 where bucket_id in ('checklists', 'veiculos', 'motoristas', 'abastecimentos', 'perfis');
