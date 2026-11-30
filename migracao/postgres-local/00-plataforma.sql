-- =============================================================================
-- Base para rodar o banco do Rodar — Gestão de Frotas num PostgreSQL PURO (sem Supabase).
--
-- As migrations (supabase/migrations) foram escritas para o Supabase e usam 4 coisas da
-- plataforma. Este arquivo cria o equivalente mínimo delas, para o schema e os dados
-- entrarem sem erro num Postgres 15+ comum:
--
--   1. os papéis anon / authenticated / service_role (as policies de RLS citam esses papéis)
--   2. auth.users (a tabela public.profiles referencia auth.users.id)
--   3. auth.uid(): o id do usuário logado. No Supabase vem do JWT; aqui vem da variável de
--      sessão request.jwt.claim.sub (o backend novo faz: set local request.jwt.claim.sub = '<uuid>')
--   4. storage.buckets / storage.objects / storage.foldername(): metadados dos arquivos (as
--      policies de acesso às fotos estão em storage.objects)
--
-- Rode UMA vez, num banco vazio, ANTES das migrations (o instalar.sh faz isso).
-- NÃO rode no Supabase (lá tudo isso já existe).
-- =============================================================================

do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then create role authenticated nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'service_role') then create role service_role nologin bypassrls; end if;
end
$$;

create schema if not exists auth;

-- Usuários de login. Mesmas colunas principais do Supabase Auth: a senha é hash bcrypt
-- (encrypted_password), compatível com qualquer biblioteca bcrypt (Node: bcrypt/bcryptjs;
-- PHP: password_verify; Python: bcrypt; .NET: BCrypt.Net). Ninguém precisa trocar a senha.
create table if not exists auth.users (
  id                  uuid primary key default gen_random_uuid(),
  email               text unique,
  encrypted_password  text,
  email_confirmed_at  timestamptz,
  last_sign_in_at     timestamptz,
  banned_until        timestamptz,
  raw_app_meta_data   jsonb,
  raw_user_meta_data  jsonb,
  created_at          timestamptz default now(),
  updated_at          timestamptz default now(),
  deleted_at          timestamptz
);

create or replace function auth.uid() returns uuid
language sql stable
as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;

create schema if not exists storage;

create table if not exists storage.buckets (
  id                 text primary key,
  name               text not null,
  public             boolean default false,
  file_size_limit    bigint,
  allowed_mime_types text[],
  created_at         timestamptz default now(),
  updated_at         timestamptz default now()
);

-- Um registro por arquivo. O arquivo em si fica no disco/servidor de arquivos, no caminho
-- <pasta-dos-arquivos>/<bucket_id>/<name> (é assim que o baixar-arquivos.mjs salva).
create table if not exists storage.objects (
  id         uuid primary key default gen_random_uuid(),
  bucket_id  text references storage.buckets (id),
  name       text,
  owner      uuid,
  owner_id   text,
  metadata   jsonb,
  created_at timestamptz default now(),
  updated_at timestamptz default now(),
  unique (bucket_id, name)
);
alter table storage.objects enable row level security;

create or replace function storage.foldername(name text) returns text[]
language plpgsql immutable
as $$
declare parts text[];
begin
  select string_to_array(name, '/') into parts;
  return parts[1:array_length(parts, 1) - 1];
end
$$;

grant usage on schema public, auth, storage to anon, authenticated, service_role;
grant execute on function auth.uid() to anon, authenticated, service_role;
grant all on all tables in schema storage to authenticated, service_role;
-- o sistema (login, criar/excluir usuários) grava os logins com o papel service_role
grant select, insert, update, delete on all tables in schema auth to service_role;

-- Como no Supabase: objetos novos em "public" nascem acessíveis a esses papéis; quem restringe
-- é a RLS e os REVOKEs das migrations.
alter default privileges in schema public grant all on tables    to anon, authenticated, service_role;
alter default privileges in schema public grant all on functions to anon, authenticated, service_role;
alter default privileges in schema public grant all on sequences to anon, authenticated, service_role;
