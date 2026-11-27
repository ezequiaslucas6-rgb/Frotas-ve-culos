-- Linhas por tabela (formato "tabela;linhas"), para conferir a exportação e a importação.
select 'public.' || c.relname,
       (xpath('/row/n/text()', query_to_xml(format('select count(*) as n from public.%I', c.relname), false, true, '')))[1]::text
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
 where n.nspname = 'public' and c.relkind in ('r', 'p')
 order by 1;
select 'auth.users', count(*)::text from auth.users;
select 'storage.objects', count(*)::text from storage.objects;
