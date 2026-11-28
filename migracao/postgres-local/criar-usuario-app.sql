-- =============================================================================
-- Usuário que o SISTEMA usa para conectar no banco (o DATABASE_URL do .env).
-- Não é superusuário: só pode "virar" os papéis das regras de acesso (como no Supabase).
--
--   psql "postgresql://postgres:SENHA@localhost:5432/frotas" -v senha="'SENHA_DO_APP'" -f criar-usuario-app.sql
-- =============================================================================
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'frotas_app') then create role frotas_app login; end if;
end $$;
alter role frotas_app with login password :senha;
-- authenticated: usuário logado (RLS); service_role: tarefas do sistema; anon: sem login
grant anon, authenticated, service_role to frotas_app;
grant usage on schema public, auth, storage to frotas_app;
do $$ begin execute format('grant connect on database %I to frotas_app', current_database()); end $$;
