-- =============================================================================
-- Cria (ou redefine a senha de) um Administrador Geral. Útil numa instalação NOVA, sem
-- dados importados, ou se ninguém lembrar a senha do admin.
--
--   psql "$URL" -v email="'admin@empresa.com.br'" -v senha="'SenhaForte123'" -v nome="'Administrador'" -f criar-admin.sql
-- =============================================================================
create extension if not exists pgcrypto;

with u as (
  insert into auth.users (email, encrypted_password, email_confirmed_at, raw_app_meta_data)
  values (lower(:email), crypt(:senha, gen_salt('bf', 10)), now(), '{"provider":"email","providers":["email"]}')
  on conflict (email) do update set encrypted_password = excluded.encrypted_password, updated_at = now()
  returning id
)
insert into public.profiles (id, nome, role, filial_id)
select id, :nome, 'admin', null from u
on conflict (id) do update set role = 'admin', filial_id = null;
