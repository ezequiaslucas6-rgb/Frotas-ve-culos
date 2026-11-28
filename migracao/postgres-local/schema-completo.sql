-- Estrutura COMPLETA do banco (Postgres puro): base da plataforma + as 15 migrations já aplicadas.
-- Gerado com pg_dump --schema-only a partir de 00-plataforma.sql + supabase/migrations. É para CONSULTA:
-- para instalar, use instalar-banco.sh (sem dados) ou importar.sh (com os dados exportados).
--
-- PostgreSQL database dump
--


-- Dumped from database version 16.15 (Ubuntu 16.15-0ubuntu0.24.04.1)
-- Dumped by pg_dump version 16.15 (Ubuntu 16.15-0ubuntu0.24.04.1)

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: auth; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA auth;


--
-- Name: private; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA private;


--
-- Name: public; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA public;


--
-- Name: SCHEMA public; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON SCHEMA public IS 'standard public schema';


--
-- Name: storage; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA storage;


--
-- Name: alerta_status; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.alerta_status AS ENUM (
    'ok',
    'proximo',
    'vencido'
);


--
-- Name: checklist_status; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.checklist_status AS ENUM (
    'ok',
    'atencao',
    'critico'
);


--
-- Name: checklist_tipo; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.checklist_tipo AS ENUM (
    'diario',
    'semanal',
    'mensal'
);


--
-- Name: combustivel; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.combustivel AS ENUM (
    'gasolina',
    'gasolina_aditivada',
    'etanol',
    'diesel_s10',
    'diesel_s500',
    'gnv'
);


--
-- Name: manutencao_situacao; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.manutencao_situacao AS ENUM (
    'aberta',
    'concluida'
);


--
-- Name: manutencao_tipo; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.manutencao_tipo AS ENUM (
    'preventiva',
    'corretiva'
);


--
-- Name: motorista_status; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.motorista_status AS ENUM (
    'ativo',
    'inativo',
    'afastado',
    'ferias'
);


--
-- Name: user_role; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.user_role AS ENUM (
    'admin',
    'supervisor',
    'motorista'
);


--
-- Name: uid(); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.uid() RETURNS uuid
    LANGUAGE sql STABLE
    AS $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;


--
-- Name: abastecimento_atualiza_km(); Type: FUNCTION; Schema: private; Owner: -
--

CREATE FUNCTION private.abastecimento_atualiza_km() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
begin
  update public.veiculos set km_atual = greatest(km_atual, new.km) where id = new.veiculo_id;
  return null;
end;
$$;


--
-- Name: checklist_atualiza_km(); Type: FUNCTION; Schema: private; Owner: -
--

CREATE FUNCTION private.checklist_atualiza_km() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
begin
  if new.km_registro is not null then
    update public.veiculos set km_atual = greatest(km_atual, new.km_registro) where id = new.veiculo_id;
  end if;
  return null;
end;
$$;


--
-- Name: checklist_avaria_critica(); Type: FUNCTION; Schema: private; Owner: -
--

CREATE FUNCTION private.checklist_avaria_critica() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
  v_itens text;
  v_desc  text;
  v_man   uuid;
  v_km    integer;
begin
  if new.status <> 'critico' then
    return null;
  end if;

  select string_agg(coalesce(i.nome, f.categoria_foto) || coalesce(': ' || nullif(btrim(f.observacao), ''), ''), '; '
                    order by coalesce(i.ordem, 9999))
    into v_itens
    from public.checklist_fotos f
    left join public.checklist_itens i on i.codigo = f.categoria_foto
   where f.checklist_id = new.id and f.severidade = 'critico';

  v_desc := format('Avaria no checklist %s de %s: %s',
                   case new.tipo when 'diario' then 'diário' else new.tipo::text end,
                   to_char(new.data_envio at time zone 'America/Porto_Velho', 'DD/MM/YYYY'),
                   coalesce(v_itens, 'item marcado como avaria'));

  select coalesce(new.km_registro, v.km_atual) into v_km from public.veiculos v where v.id = new.veiculo_id;

  -- conserto já pendente (aberto por checklist): acrescenta, não duplica a manutenção
  select m.id into v_man
    from public.manutencoes m
   where m.veiculo_id = new.veiculo_id and m.situacao = 'aberta' and m.tipo = 'corretiva' and m.checklist_id is not null
   order by m.created_at desc
   limit 1;

  if v_man is null then
    insert into public.manutencoes
      (veiculo_id, filial_id, tipo, custo, descricao, km_registro, data_manutencao, situacao, checklist_id, created_by)
    values
      (new.veiculo_id, new.filial_id, 'corretiva', 0, v_desc, v_km,
       (now() at time zone 'America/Porto_Velho')::date, 'aberta', new.id, new.supervisor_id)
    returning id into v_man;
  else
    update public.manutencoes set descricao = descricao || E'\n' || v_desc where id = v_man;
  end if;

  insert into public.veiculo_bloqueios (veiculo_id, filial_id, checklist_id, manutencao_id, motivo)
  values (new.veiculo_id, new.filial_id, new.id, v_man, v_desc)
  on conflict (veiculo_id) where liberado_em is null do nothing;

  return null;
end;
$$;


--
-- Name: is_admin(); Type: FUNCTION; Schema: private; Owner: -
--

CREATE FUNCTION private.is_admin() RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
  select exists (
    select 1 from public.profiles p
    where p.id = (select auth.uid()) and p.role = 'admin'
  );
$$;


--
-- Name: manutencao_libera_veiculo(); Type: FUNCTION; Schema: private; Owner: -
--

CREATE FUNCTION private.manutencao_libera_veiculo() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
begin
  update public.veiculo_bloqueios
     set liberado_em = now(), liberado_por = (select auth.uid()), liberacao = 'conserto',
         liberacao_obs = 'Manutenção concluída'
   where manutencao_id = new.id and liberado_em is null;
  return null;
end;
$$;


--
-- Name: manutencao_situacao(); Type: FUNCTION; Schema: private; Owner: -
--

CREATE FUNCTION private.manutencao_situacao() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
begin
  if old.situacao = 'concluida' and new.situacao = 'aberta' then
    raise exception 'Uma manutenção concluída não pode ser reaberta' using errcode = '23514';
  end if;
  if old.situacao = 'aberta' and new.situacao = 'concluida' then
    new.concluida_em  := now();
    new.concluida_por := (select auth.uid());
  end if;
  return new;
end;
$$;


--
-- Name: meu_motorista_id(); Type: FUNCTION; Schema: private; Owner: -
--

CREATE FUNCTION private.meu_motorista_id() RETURNS uuid
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
  select m.id
    from public.motoristas m
    join public.profiles p on p.id = m.user_id and p.role = 'motorista'
   where m.user_id = (select auth.uid()) and m.status <> 'inativo';
$$;


--
-- Name: meus_veiculos(); Type: FUNCTION; Schema: private; Owner: -
--

CREATE FUNCTION private.meus_veiculos() RETURNS uuid[]
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
  select coalesce(array_agg(v.id), '{}')
    from public.veiculos v
   where v.motorista_id = (select private.meu_motorista_id());
$$;


--
-- Name: minha_filial_motorista(); Type: FUNCTION; Schema: private; Owner: -
--

CREATE FUNCTION private.minha_filial_motorista() RETURNS uuid
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
  select m.filial_id from public.motoristas m where m.id = (select private.meu_motorista_id());
$$;


--
-- Name: motorista_pode_enviar(text); Type: FUNCTION; Schema: private; Owner: -
--

CREATE FUNCTION private.motorista_pode_enviar(p_name text) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
  select exists (
    select 1
      from public.veiculos v
     where array[v.id] <@ (select private.meus_veiculos())
       and (storage.foldername(p_name))[1] = v.filial_id::text
       and (storage.foldername(p_name))[2] = v.id::text
  );
$$;


--
-- Name: motorista_pode_enviar_checklist(text); Type: FUNCTION; Schema: private; Owner: -
--

CREATE FUNCTION private.motorista_pode_enviar_checklist(p_name text) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
  select (select private.meu_motorista_id()) is not null
     and cardinality((select private.meus_veiculos())) > 0
     and cardinality(storage.foldername(p_name)) = 2
     and (storage.foldername(p_name))[1] = (select private.minha_filial_motorista())::text
     and not exists (
       select 1 from public.checklists c where c.id::text = (storage.foldername(p_name))[2]
     );
$$;


--
-- Name: motorista_pode_ler(text, text); Type: FUNCTION; Schema: private; Owner: -
--

CREATE FUNCTION private.motorista_pode_ler(p_bucket text, p_name text) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
  select case
    when (select private.meu_motorista_id()) is null then false
    when p_bucket = 'motoristas' then exists (
      select 1 from public.motoristas m
       where m.id = (select private.meu_motorista_id()) and p_name in (m.cnh_frente_url, m.cnh_verso_url))
    when p_bucket = 'veiculos' then exists (
      select 1 from public.veiculos v
       where array[v.id] <@ (select private.meus_veiculos()) and p_name in (v.documento_url, v.foto_geral_url))
    when p_bucket = 'abastecimentos' then private.motorista_pode_enviar(p_name)
    else false
  end;
$$;


--
-- Name: motorista_ve_checklist(text); Type: FUNCTION; Schema: private; Owner: -
--

CREATE FUNCTION private.motorista_ve_checklist(p_name text) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
  select exists (
    select 1 from public.checklists c
     where c.id::text = (storage.foldername(p_name))[2]
       and c.motorista_id = (select private.meu_motorista_id())
  );
$$;


--
-- Name: motoristas_protege_acesso(); Type: FUNCTION; Schema: private; Owner: -
--

CREATE FUNCTION private.motoristas_protege_acesso() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
begin
  if current_user in ('authenticated', 'anon')
     and ((tg_op = 'INSERT' and new.user_id is not null)
          or (tg_op = 'UPDATE' and new.user_id is distinct from old.user_id)) then
    raise exception 'O acesso do motorista é gerenciado pelo sistema' using errcode = '42501';
  end if;
  return new;
end;
$$;


--
-- Name: motoristas_sincroniza_perfil(); Type: FUNCTION; Schema: private; Owner: -
--

CREATE FUNCTION private.motoristas_sincroniza_perfil() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
begin
  if new.user_id is not null then
    update public.profiles
       set nome = new.nome, filial_id = new.filial_id
     where id = new.user_id and role = 'motorista';
  end if;
  return null;
end;
$$;


--
-- Name: my_filial_id(); Type: FUNCTION; Schema: private; Owner: -
--

CREATE FUNCTION private.my_filial_id() RETURNS uuid
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
  select p.filial_id from public.profiles p
   where p.id = (select auth.uid()) and p.role = 'supervisor';
$$;


--
-- Name: protege_autor_checklist(); Type: FUNCTION; Schema: private; Owner: -
--

CREATE FUNCTION private.protege_autor_checklist() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
begin
  if old.role <> 'motorista' and exists (select 1 from public.checklists c where c.supervisor_id = old.id) then
    raise exception 'O usuário possui checklists registrados (histórico preservado)' using errcode = '23503';
  end if;
  return old;
end;
$$;


--
-- Name: atualizar_meu_perfil(text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.atualizar_meu_perfil(p_nome text, p_avatar_url text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
  v_uid  uuid := (select auth.uid());
  v_role public.user_role;
begin
  select p.role into v_role from public.profiles p where p.id = v_uid;
  if v_role is null then
    raise exception 'Perfil não encontrado' using errcode = '42501';
  end if;
  if p_avatar_url is not null and left(p_avatar_url, 37) <> v_uid::text || '/' then
    raise exception 'Foto de perfil inválida' using errcode = '22023';
  end if;

  update public.profiles
     set nome       = case when v_role = 'motorista' then nome
                           else coalesce(nullif(btrim(p_nome), ''), nome) end,
         avatar_url = p_avatar_url
   where id = v_uid;
end;
$$;


--
-- Name: decidir_liberacao_diaria(uuid, boolean, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.decidir_liberacao_diaria(p_veiculo_id uuid, p_liberado boolean, p_observacao text DEFAULT NULL::text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
  v_filial uuid;
begin
  select v.filial_id into v_filial from public.veiculos v where v.id = p_veiculo_id;
  -- coalesce: para quem não é supervisor my_filial_id() é nulo, e "nulo" não pode autorizar
  if v_filial is null
     or not ((select private.is_admin()) or coalesce(v_filial = (select private.my_filial_id()), false)) then
    raise exception 'Somente o supervisor da filial ou o Administrador Geral decide a liberação' using errcode = '42501';
  end if;
  if p_liberado is null then
    raise exception 'Informe se o veículo está liberado' using errcode = '23514';
  end if;
  insert into public.liberacoes_diarias (veiculo_id, filial_id, dia, liberado, observacao, decidido_por, decidido_em)
  values (p_veiculo_id, v_filial, (now() at time zone 'America/Porto_Velho')::date, p_liberado,
          nullif(btrim(left(coalesce(p_observacao, ''), 300)), ''), (select auth.uid()), now())
  on conflict (veiculo_id, dia) do update
     set liberado = excluded.liberado, observacao = excluded.observacao,
         decidido_por = excluded.decidido_por, decidido_em = excluded.decidido_em;
end;
$$;


--
-- Name: definir_modelo_checklist(public.checklist_tipo, text[]); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.definir_modelo_checklist(p_tipo public.checklist_tipo, p_itens text[]) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
begin
  if not (select private.is_admin()) then
    raise exception 'Somente o Administrador Geral altera os modelos de checklist' using errcode = '42501';
  end if;
  if exists (
    select 1 from unnest(coalesce(p_itens, '{}')) x
     where not exists (select 1 from public.checklist_itens i where i.codigo = x and i.ativo)
  ) then
    raise exception 'Item de checklist inválido' using errcode = '23514';
  end if;
  if not exists (
    select 1 from public.checklist_itens i where i.codigo = any (p_itens) and i.ativo and not i.condicional
  ) then
    raise exception 'O checklist precisa de ao menos uma foto obrigatória' using errcode = '23514';
  end if;

  delete from public.checklist_modelo where tipo = p_tipo;
  insert into public.checklist_modelo (tipo, item)
  select distinct p_tipo, x from unnest(p_itens) x;
end;
$$;


--
-- Name: liberar_veiculo(uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.liberar_veiculo(p_veiculo_id uuid, p_motivo text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
  v_filial uuid;
begin
  select v.filial_id into v_filial from public.veiculos v where v.id = p_veiculo_id;
  -- coalesce: para quem não é supervisor my_filial_id() é nulo, e "nulo" não pode autorizar
  if v_filial is null
     or not ((select private.is_admin()) or coalesce(v_filial = (select private.my_filial_id()), false)) then
    raise exception 'Somente o supervisor da filial ou o Administrador Geral libera o veículo' using errcode = '42501';
  end if;
  if char_length(btrim(coalesce(p_motivo, ''))) < 5 then
    raise exception 'Informe o motivo da liberação (mínimo 5 caracteres)' using errcode = '23514';
  end if;
  update public.veiculo_bloqueios
     set liberado_em = now(), liberado_por = (select auth.uid()), liberacao = 'responsavel',
         liberacao_obs = btrim(p_motivo)
   where veiculo_id = p_veiculo_id and liberado_em is null;
  if not found then
    raise exception 'O veículo já está liberado' using errcode = '23514';
  end if;
end;
$$;


--
-- Name: salvar_checklist(uuid, public.checklist_tipo, uuid, uuid, text, integer, jsonb, jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.salvar_checklist(p_id uuid, p_tipo public.checklist_tipo, p_veiculo_id uuid, p_motorista_id uuid, p_observacoes text, p_km integer, p_fotos jsonb, p_respostas jsonb DEFAULT '{}'::jsonb) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
declare
  v_filial       uuid;
  v_rotulo       text := case p_tipo when 'diario' then 'diário' else p_tipo::text end;
  v_obrigatorios text[];
  v_condicionais text[];
  v_esperados    text[];
  v_enviados     text[];
  v_respostas    jsonb := '{}'::jsonb;
  v_item         text;
  v_status       public.checklist_status;
begin
  select v.filial_id into v_filial from public.veiculos v where v.id = p_veiculo_id;
  if v_filial is null then
    raise exception 'Veículo não encontrado ou sem permissão de acesso' using errcode = '42501';
  end if;

  select coalesce(array_agg(i.codigo order by i.ordem) filter (where not i.condicional), '{}'),
         coalesce(array_agg(i.codigo order by i.ordem) filter (where i.condicional), '{}')
    into v_obrigatorios, v_condicionais
    from public.checklist_modelo m
    join public.checklist_itens i on i.codigo = m.item
   where m.tipo = p_tipo and i.ativo;
  if cardinality(v_obrigatorios) = 0 then
    raise exception 'O checklist % não tem fotos configuradas', v_rotulo using errcode = '23514';
  end if;

  -- perguntas Sim/Não: todas respondidas; a foto entra só quando a resposta é Sim
  v_esperados := v_obrigatorios;
  foreach v_item in array v_condicionais loop
    if jsonb_typeof(coalesce(p_respostas, '{}'::jsonb) -> v_item) is distinct from 'boolean' then
      raise exception 'Responda a pergunta "%" (Sim ou Não)',
        (select coalesce(i.pergunta, i.nome) from public.checklist_itens i where i.codigo = v_item)
        using errcode = '23514';
    end if;
    v_respostas := v_respostas || jsonb_build_object(v_item, (p_respostas ->> v_item)::boolean);
    if (p_respostas ->> v_item)::boolean then
      v_esperados := v_esperados || v_item;
    end if;
  end loop;

  if jsonb_typeof(p_fotos) is distinct from 'array' then
    raise exception 'Fotos do checklist inválidas' using errcode = '23514';
  end if;
  select coalesce(array_agg(f ->> 'categoria_foto'), '{}') into v_enviados from jsonb_array_elements(p_fotos) f;
  if cardinality(v_enviados) <> cardinality(v_esperados)
     or (select count(distinct x) from unnest(v_enviados) x) <> cardinality(v_esperados)
     or not (v_enviados <@ v_esperados) then
    raise exception 'O checklist % exige % foto(s), uma por item', v_rotulo, cardinality(v_esperados)
      using errcode = '23514';
  end if;

  -- a foto de um vazamento/avaria declarado não pode ficar como "conforme"
  if exists (
    select 1 from jsonb_array_elements(p_fotos) f
     where f ->> 'categoria_foto' = any (v_condicionais) and coalesce(f ->> 'severidade', 'ok') = 'ok'
  ) then
    raise exception 'Classifique o vazamento ou a avaria como Atenção ou Avaria' using errcode = '23514';
  end if;

  select case
           when bool_or(coalesce(f ->> 'severidade', 'ok') = 'critico') then 'critico'
           when bool_or(coalesce(f ->> 'severidade', 'ok') = 'atencao') then 'atencao'
           else 'ok'
         end::public.checklist_status
    into v_status
    from jsonb_array_elements(p_fotos) f;

  insert into public.checklists
    (id, tipo, veiculo_id, motorista_id, filial_id, observacoes_gerais, status, km_registro, respostas)
  values
    (p_id, p_tipo, p_veiculo_id, p_motorista_id, v_filial, nullif(btrim(p_observacoes), ''), v_status, p_km, v_respostas);

  insert into public.checklist_fotos
    (checklist_id, categoria_foto, foto_url, observacao, severidade, marcadores)
  select p_id,
         f ->> 'categoria_foto',
         f ->> 'foto_url',
         nullif(btrim(f ->> 'observacao'), ''),
         coalesce(f ->> 'severidade', 'ok')::public.checklist_status,
         coalesce(f -> 'marcadores', '[]'::jsonb)
    from jsonb_array_elements(p_fotos) f;

  if p_km is not null then
    update public.veiculos set km_atual = greatest(km_atual, p_km) where id = p_veiculo_id;
  end if;

  return p_id;
end;
$$;


--
-- Name: somente_checklist_diario(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.somente_checklist_diario() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
begin
  if new.tipo is distinct from 'diario'::public.checklist_tipo then
    raise exception 'Só o checklist diário está em uso (o semanal e o mensal foram retirados).'
      using errcode = 'check_violation';
  end if;
  return new;
end;
$$;


--
-- Name: foldername(text); Type: FUNCTION; Schema: storage; Owner: -
--

CREATE FUNCTION storage.foldername(name text) RETURNS text[]
    LANGUAGE plpgsql IMMUTABLE
    AS $$
declare parts text[];
begin
  select string_to_array(name, '/') into parts;
  return parts[1:array_length(parts, 1) - 1];
end
$$;


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: users; Type: TABLE; Schema: auth; Owner: -
--

CREATE TABLE auth.users (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    email text,
    encrypted_password text,
    email_confirmed_at timestamp with time zone,
    last_sign_in_at timestamp with time zone,
    banned_until timestamp with time zone,
    raw_app_meta_data jsonb,
    raw_user_meta_data jsonb,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now(),
    deleted_at timestamp with time zone
);


--
-- Name: abastecimentos; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.abastecimentos (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    veiculo_id uuid NOT NULL,
    filial_id uuid NOT NULL,
    motorista_id uuid,
    registrado_por uuid DEFAULT auth.uid(),
    data_abastecimento date DEFAULT CURRENT_DATE NOT NULL,
    km integer NOT NULL,
    litros numeric(9,3) NOT NULL,
    valor_total numeric(12,2) NOT NULL,
    preco_litro numeric(10,3) GENERATED ALWAYS AS (round((valor_total / litros), 3)) STORED,
    combustivel public.combustivel NOT NULL,
    tanque_cheio boolean DEFAULT true NOT NULL,
    posto text,
    comprovante_url text,
    observacao text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    valor_bruto numeric(12,2),
    desconto numeric(12,2) DEFAULT 0 NOT NULL,
    leitura_cupom jsonb,
    CONSTRAINT abastecimentos_desconto_ck CHECK ((((valor_bruto IS NULL) AND (desconto = (0)::numeric)) OR ((valor_bruto IS NOT NULL) AND (valor_bruto > (0)::numeric) AND (desconto >= (0)::numeric) AND (desconto < valor_bruto) AND (valor_total = (valor_bruto - desconto))))),
    CONSTRAINT abastecimentos_km_check CHECK ((km >= 0)),
    CONSTRAINT abastecimentos_leitura_ck CHECK (((leitura_cupom IS NULL) OR ((jsonb_typeof(leitura_cupom) = 'object'::text) AND (pg_column_size(leitura_cupom) <= 8192)))),
    CONSTRAINT abastecimentos_litros_check CHECK (((litros > (0)::numeric) AND (litros <= (5000)::numeric))),
    CONSTRAINT abastecimentos_observacao_check CHECK ((char_length(observacao) <= 1000)),
    CONSTRAINT abastecimentos_posto_check CHECK ((char_length(posto) <= 120)),
    CONSTRAINT abastecimentos_valor_total_check CHECK ((valor_total > (0)::numeric))
);


--
-- Name: COLUMN abastecimentos.valor_total; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.abastecimentos.valor_total IS 'Valor líquido pago pelo combustível';


--
-- Name: COLUMN abastecimentos.valor_bruto; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.abastecimentos.valor_bruto IS 'Valor total do combustível no cupom, antes do desconto';


--
-- Name: COLUMN abastecimentos.desconto; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.abastecimentos.desconto IS 'Desconto do combustível (valor_total = valor_bruto − desconto)';


--
-- Name: COLUMN abastecimentos.leitura_cupom; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.abastecimentos.leitura_cupom IS 'Valores lidos da foto do cupom pela leitura automática (conferência)';


--
-- Name: checklist_fotos; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.checklist_fotos (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    checklist_id uuid NOT NULL,
    categoria_foto text NOT NULL,
    foto_url text NOT NULL,
    observacao text,
    severidade public.checklist_status DEFAULT 'ok'::public.checklist_status NOT NULL,
    marcadores jsonb DEFAULT '[]'::jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT checklist_fotos_marcadores_check CHECK ((jsonb_typeof(marcadores) = 'array'::text))
);


--
-- Name: checklist_itens; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.checklist_itens (
    codigo text NOT NULL,
    nome text NOT NULL,
    grupo text NOT NULL,
    instrucao text,
    pergunta text,
    ordem integer NOT NULL,
    condicional boolean DEFAULT false NOT NULL,
    ativo boolean DEFAULT true NOT NULL,
    CONSTRAINT checklist_itens_codigo_check CHECK ((codigo ~ '^[a-z0-9_]{2,40}$'::text)),
    CONSTRAINT checklist_itens_grupo_check CHECK ((char_length(btrim(grupo)) >= 2)),
    CONSTRAINT checklist_itens_nome_check CHECK ((char_length(btrim(nome)) >= 2)),
    CONSTRAINT checklist_itens_pergunta_chk CHECK (((NOT condicional) OR (pergunta IS NOT NULL)))
);


--
-- Name: checklist_modelo; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.checklist_modelo (
    tipo public.checklist_tipo NOT NULL,
    item text NOT NULL
);


--
-- Name: checklist_rascunhos; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.checklist_rascunhos (
    user_id uuid DEFAULT auth.uid() NOT NULL,
    dados jsonb NOT NULL,
    atualizado_em timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT checklist_rascunhos_dados_check CHECK ((jsonb_typeof(dados) = 'object'::text))
);


--
-- Name: checklists; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.checklists (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    veiculo_id uuid NOT NULL,
    motorista_id uuid NOT NULL,
    filial_id uuid NOT NULL,
    supervisor_id uuid DEFAULT auth.uid(),
    data_envio timestamp with time zone DEFAULT now() NOT NULL,
    observacoes_gerais text,
    status public.checklist_status DEFAULT 'ok'::public.checklist_status NOT NULL,
    km_registro integer,
    tipo public.checklist_tipo DEFAULT 'diario'::public.checklist_tipo NOT NULL,
    respostas jsonb DEFAULT '{}'::jsonb NOT NULL,
    CONSTRAINT checklists_km_registro_check CHECK ((km_registro >= 0)),
    CONSTRAINT checklists_respostas_chk CHECK ((jsonb_typeof(respostas) = 'object'::text))
);


--
-- Name: filiais; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.filiais (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    nome_cidade text NOT NULL,
    uf character(2) NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT filiais_nome_cidade_check CHECK ((char_length(btrim(nome_cidade)) >= 2)),
    CONSTRAINT filiais_uf_check CHECK ((uf ~ '^[A-Z]{2}$'::text))
);


--
-- Name: liberacoes_diarias; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.liberacoes_diarias (
    veiculo_id uuid NOT NULL,
    filial_id uuid NOT NULL,
    dia date NOT NULL,
    liberado boolean NOT NULL,
    observacao text,
    decidido_por uuid,
    decidido_em timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT liberacoes_diarias_observacao_check CHECK (((observacao IS NULL) OR (char_length(observacao) <= 300)))
);


--
-- Name: manutencoes; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.manutencoes (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    veiculo_id uuid NOT NULL,
    filial_id uuid NOT NULL,
    tipo public.manutencao_tipo NOT NULL,
    custo numeric(12,2) DEFAULT 0 NOT NULL,
    descricao text NOT NULL,
    km_registro integer NOT NULL,
    data_manutencao date DEFAULT CURRENT_DATE NOT NULL,
    status_alerta public.alerta_status DEFAULT 'ok'::public.alerta_status NOT NULL,
    proxima_revisao_km integer,
    proxima_revisao_data date,
    fornecedor text,
    created_by uuid DEFAULT auth.uid(),
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    situacao public.manutencao_situacao DEFAULT 'concluida'::public.manutencao_situacao NOT NULL,
    checklist_id uuid,
    concluida_em timestamp with time zone,
    concluida_por uuid,
    CONSTRAINT manutencoes_custo_check CHECK ((custo >= (0)::numeric)),
    CONSTRAINT manutencoes_descricao_check CHECK ((char_length(btrim(descricao)) >= 3)),
    CONSTRAINT manutencoes_km_registro_check CHECK ((km_registro >= 0)),
    CONSTRAINT manutencoes_proxima_revisao_km_check CHECK ((proxima_revisao_km >= 0))
);


--
-- Name: motoristas; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.motoristas (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    filial_id uuid NOT NULL,
    nome text NOT NULL,
    cpf text,
    email text NOT NULL,
    whatsapp text,
    cnh text,
    status public.motorista_status DEFAULT 'ativo'::public.motorista_status NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    user_id uuid,
    cnh_categoria text,
    cnh_validade date,
    cnh_primeira_habilitacao date,
    cnh_emissao date,
    cnh_uf character(2),
    cnh_ear boolean DEFAULT false NOT NULL,
    cnh_observacoes text,
    cnh_frente_url text,
    cnh_verso_url text,
    folgas_fim_semana date[] DEFAULT '{}'::date[] NOT NULL,
    CONSTRAINT motoristas_cnh_categoria_check CHECK ((cnh_categoria ~ '^(ACC|A|B|C|D|E|AB|AC|AD|AE)$'::text)),
    CONSTRAINT motoristas_cnh_check CHECK ((cnh ~ '^[0-9]{11}$'::text)),
    CONSTRAINT motoristas_cnh_datas_chk CHECK ((((cnh_validade IS NULL) OR (cnh_emissao IS NULL) OR (cnh_validade > cnh_emissao)) AND ((cnh_emissao IS NULL) OR (cnh_primeira_habilitacao IS NULL) OR (cnh_emissao >= cnh_primeira_habilitacao)))),
    CONSTRAINT motoristas_cnh_observacoes_check CHECK ((char_length(cnh_observacoes) <= 500)),
    CONSTRAINT motoristas_cnh_uf_check CHECK ((cnh_uf ~ '^[A-Z]{2}$'::text)),
    CONSTRAINT motoristas_cpf_check CHECK ((cpf ~ '^[0-9]{11}$'::text)),
    CONSTRAINT motoristas_email_check CHECK ((email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'::text)),
    CONSTRAINT motoristas_folgas_chk CHECK ((cardinality(folgas_fim_semana) <= 60)),
    CONSTRAINT motoristas_nome_check CHECK ((char_length(btrim(nome)) >= 2)),
    CONSTRAINT motoristas_whatsapp_check CHECK ((whatsapp ~ '^55[0-9]{10,11}$'::text))
);


--
-- Name: profiles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.profiles (
    id uuid NOT NULL,
    nome text NOT NULL,
    role public.user_role DEFAULT 'supervisor'::public.user_role NOT NULL,
    filial_id uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    avatar_url text,
    CONSTRAINT profiles_nome_check CHECK ((char_length(btrim(nome)) >= 2)),
    CONSTRAINT profiles_role_filial_chk CHECK ((((role = 'admin'::public.user_role) AND (filial_id IS NULL)) OR ((role = ANY (ARRAY['supervisor'::public.user_role, 'motorista'::public.user_role])) AND (filial_id IS NOT NULL))))
);


--
-- Name: push_disparos; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.push_disparos (
    momento text NOT NULL,
    dia date NOT NULL,
    iniciado_em timestamp with time zone DEFAULT now() NOT NULL,
    concluido_em timestamp with time zone,
    enviados integer DEFAULT 0 NOT NULL,
    CONSTRAINT push_disparos_momento_check CHECK ((momento = ANY (ARRAY['0800'::text, '0830'::text])))
);


--
-- Name: push_dispositivos; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.push_dispositivos (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    tipo text NOT NULL,
    destino text NOT NULL,
    chave_p256dh text,
    chave_auth text,
    user_agent text,
    criado_em timestamp with time zone DEFAULT now() NOT NULL,
    atualizado_em timestamp with time zone DEFAULT now() NOT NULL,
    ultimo_envio_em timestamp with time zone,
    CONSTRAINT push_dispositivos_destino_check CHECK (((char_length(destino) >= 20) AND (char_length(destino) <= 4000))),
    CONSTRAINT push_dispositivos_tipo_check CHECK ((tipo = ANY (ARRAY['web'::text, 'fcm'::text]))),
    CONSTRAINT push_dispositivos_user_agent_check CHECK ((char_length(user_agent) <= 300)),
    CONSTRAINT push_dispositivos_web_chaves_chk CHECK (((tipo <> 'web'::text) OR ((chave_p256dh IS NOT NULL) AND (chave_auth IS NOT NULL))))
);


--
-- Name: veiculo_bloqueios; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.veiculo_bloqueios (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    veiculo_id uuid NOT NULL,
    filial_id uuid NOT NULL,
    checklist_id uuid,
    manutencao_id uuid,
    motivo text NOT NULL,
    bloqueado_em timestamp with time zone DEFAULT now() NOT NULL,
    liberado_em timestamp with time zone,
    liberado_por uuid,
    liberacao text,
    liberacao_obs text,
    CONSTRAINT veiculo_bloqueios_liberacao_check CHECK ((liberacao = ANY (ARRAY['conserto'::text, 'responsavel'::text]))),
    CONSTRAINT veiculo_bloqueios_liberacao_chk CHECK (((liberado_em IS NULL) = (liberacao IS NULL)))
);


--
-- Name: veiculos; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.veiculos (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    filial_id uuid NOT NULL,
    placa text NOT NULL,
    marca text,
    modelo text,
    ano smallint,
    documento_url text,
    foto_geral_url text,
    km_atual integer DEFAULT 0 NOT NULL,
    intervalo_revisao_km integer DEFAULT 10000 NOT NULL,
    intervalo_revisao_dias integer DEFAULT 180 NOT NULL,
    proxima_revisao_km integer,
    proxima_revisao_data date,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    motorista_id uuid,
    CONSTRAINT veiculos_ano_check CHECK (((ano >= 1950) AND (ano <= 2100))),
    CONSTRAINT veiculos_intervalo_revisao_dias_check CHECK ((intervalo_revisao_dias > 0)),
    CONSTRAINT veiculos_intervalo_revisao_km_check CHECK ((intervalo_revisao_km > 0)),
    CONSTRAINT veiculos_km_atual_check CHECK ((km_atual >= 0)),
    CONSTRAINT veiculos_placa_check CHECK ((placa ~ '^[A-Z]{3}[0-9][A-Z0-9][0-9]{2}$'::text)),
    CONSTRAINT veiculos_proxima_revisao_km_check CHECK ((proxima_revisao_km >= 0))
);


--
-- Name: vw_veiculos_painel; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.vw_veiculos_painel WITH (security_invoker='true') AS
 SELECT v.id,
    v.filial_id,
    v.placa,
    v.marca,
    v.modelo,
    v.ano,
    v.km_atual,
    v.foto_geral_url,
    v.documento_url,
    v.intervalo_revisao_km,
    v.intervalo_revisao_dias,
    v.proxima_revisao_km,
    v.proxima_revisao_data,
    v.created_at,
    f.nome_cidade,
    f.uf,
    c.id AS ultimo_checklist_id,
    c.status AS ultimo_checklist_status,
    c.data_envio AS ultimo_checklist_em,
    ( SELECT max(m.data_manutencao) AS max
           FROM public.manutencoes m
          WHERE ((m.veiculo_id = v.id) AND (m.tipo = 'corretiva'::public.manutencao_tipo) AND (m.situacao = 'concluida'::public.manutencao_situacao))) AS ultima_corretiva_em,
    ( SELECT m.id
           FROM public.manutencoes m
          WHERE ((m.veiculo_id = v.id) AND (m.tipo = 'preventiva'::public.manutencao_tipo))
          ORDER BY m.data_manutencao DESC, m.created_at DESC
         LIMIT 1) AS ultima_preventiva_id,
    v.motorista_id,
    mo.nome AS motorista_nome,
    b.id AS bloqueio_id,
    b.bloqueado_em,
    b.motivo AS bloqueio_motivo,
    b.checklist_id AS bloqueio_checklist_id,
    b.manutencao_id AS bloqueio_manutencao_id,
    ( SELECT max(lb.liberado_em) AS max
           FROM public.veiculo_bloqueios lb
          WHERE (lb.veiculo_id = v.id)) AS ultima_liberacao_em,
    ( SELECT (count(*))::integer AS count
           FROM public.manutencoes ma
          WHERE ((ma.veiculo_id = v.id) AND (ma.situacao = 'aberta'::public.manutencao_situacao))) AS manutencoes_abertas,
    ( SELECT max(cs.data_envio) AS max
           FROM public.checklists cs
          WHERE ((cs.veiculo_id = v.id) AND (cs.tipo = ANY (ARRAY['semanal'::public.checklist_tipo, 'mensal'::public.checklist_tipo])))) AS ultimo_semanal_em,
    ( SELECT max(cm.data_envio) AS max
           FROM public.checklists cm
          WHERE ((cm.veiculo_id = v.id) AND (cm.tipo = 'mensal'::public.checklist_tipo))) AS ultimo_mensal_em,
    ld.liberado AS liberacao_diaria,
    ld.decidido_em AS liberacao_diaria_em,
    ld.observacao AS liberacao_diaria_obs,
    mo.folgas_fim_semana AS motorista_folgas
   FROM (((((public.veiculos v
     JOIN public.filiais f ON ((f.id = v.filial_id)))
     LEFT JOIN public.motoristas mo ON ((mo.id = v.motorista_id)))
     LEFT JOIN public.veiculo_bloqueios b ON (((b.veiculo_id = v.id) AND (b.liberado_em IS NULL))))
     LEFT JOIN public.liberacoes_diarias ld ON (((ld.veiculo_id = v.id) AND (ld.dia = ((now() AT TIME ZONE 'America/Porto_Velho'::text))::date))))
     LEFT JOIN LATERAL ( SELECT ck.id,
            ck.status,
            ck.data_envio
           FROM public.checklists ck
          WHERE (ck.veiculo_id = v.id)
          ORDER BY ck.data_envio DESC
         LIMIT 1) c ON (true));


--
-- Name: buckets; Type: TABLE; Schema: storage; Owner: -
--

CREATE TABLE storage.buckets (
    id text NOT NULL,
    name text NOT NULL,
    public boolean DEFAULT false,
    file_size_limit bigint,
    allowed_mime_types text[],
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now()
);


--
-- Name: objects; Type: TABLE; Schema: storage; Owner: -
--

CREATE TABLE storage.objects (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    bucket_id text,
    name text,
    owner uuid,
    owner_id text,
    metadata jsonb,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now()
);


--
-- Name: users users_email_key; Type: CONSTRAINT; Schema: auth; Owner: -
--

ALTER TABLE ONLY auth.users
    ADD CONSTRAINT users_email_key UNIQUE (email);


--
-- Name: users users_pkey; Type: CONSTRAINT; Schema: auth; Owner: -
--

ALTER TABLE ONLY auth.users
    ADD CONSTRAINT users_pkey PRIMARY KEY (id);


--
-- Name: abastecimentos abastecimentos_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.abastecimentos
    ADD CONSTRAINT abastecimentos_pkey PRIMARY KEY (id);


--
-- Name: checklist_fotos checklist_fotos_checklist_id_categoria_foto_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.checklist_fotos
    ADD CONSTRAINT checklist_fotos_checklist_id_categoria_foto_key UNIQUE (checklist_id, categoria_foto);


--
-- Name: checklist_fotos checklist_fotos_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.checklist_fotos
    ADD CONSTRAINT checklist_fotos_pkey PRIMARY KEY (id);


--
-- Name: checklist_itens checklist_itens_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.checklist_itens
    ADD CONSTRAINT checklist_itens_pkey PRIMARY KEY (codigo);


--
-- Name: checklist_modelo checklist_modelo_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.checklist_modelo
    ADD CONSTRAINT checklist_modelo_pkey PRIMARY KEY (tipo, item);


--
-- Name: checklist_rascunhos checklist_rascunhos_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.checklist_rascunhos
    ADD CONSTRAINT checklist_rascunhos_pkey PRIMARY KEY (user_id);


--
-- Name: checklists checklists_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.checklists
    ADD CONSTRAINT checklists_pkey PRIMARY KEY (id);


--
-- Name: filiais filiais_nome_cidade_uf_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.filiais
    ADD CONSTRAINT filiais_nome_cidade_uf_key UNIQUE (nome_cidade, uf);


--
-- Name: filiais filiais_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.filiais
    ADD CONSTRAINT filiais_pkey PRIMARY KEY (id);


--
-- Name: liberacoes_diarias liberacoes_diarias_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.liberacoes_diarias
    ADD CONSTRAINT liberacoes_diarias_pkey PRIMARY KEY (veiculo_id, dia);


--
-- Name: manutencoes manutencoes_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.manutencoes
    ADD CONSTRAINT manutencoes_pkey PRIMARY KEY (id);


--
-- Name: motoristas motoristas_filial_id_cpf_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.motoristas
    ADD CONSTRAINT motoristas_filial_id_cpf_key UNIQUE (filial_id, cpf);


--
-- Name: motoristas motoristas_id_filial_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.motoristas
    ADD CONSTRAINT motoristas_id_filial_id_key UNIQUE (id, filial_id);


--
-- Name: motoristas motoristas_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.motoristas
    ADD CONSTRAINT motoristas_pkey PRIMARY KEY (id);


--
-- Name: motoristas motoristas_user_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.motoristas
    ADD CONSTRAINT motoristas_user_id_key UNIQUE (user_id);


--
-- Name: profiles profiles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.profiles
    ADD CONSTRAINT profiles_pkey PRIMARY KEY (id);


--
-- Name: push_disparos push_disparos_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.push_disparos
    ADD CONSTRAINT push_disparos_pkey PRIMARY KEY (momento, dia);


--
-- Name: push_dispositivos push_dispositivos_destino_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.push_dispositivos
    ADD CONSTRAINT push_dispositivos_destino_key UNIQUE (destino);


--
-- Name: push_dispositivos push_dispositivos_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.push_dispositivos
    ADD CONSTRAINT push_dispositivos_pkey PRIMARY KEY (id);


--
-- Name: veiculo_bloqueios veiculo_bloqueios_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.veiculo_bloqueios
    ADD CONSTRAINT veiculo_bloqueios_pkey PRIMARY KEY (id);


--
-- Name: veiculos veiculos_id_filial_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.veiculos
    ADD CONSTRAINT veiculos_id_filial_id_key UNIQUE (id, filial_id);


--
-- Name: veiculos veiculos_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.veiculos
    ADD CONSTRAINT veiculos_pkey PRIMARY KEY (id);


--
-- Name: veiculos veiculos_placa_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.veiculos
    ADD CONSTRAINT veiculos_placa_key UNIQUE (placa);


--
-- Name: buckets buckets_pkey; Type: CONSTRAINT; Schema: storage; Owner: -
--

ALTER TABLE ONLY storage.buckets
    ADD CONSTRAINT buckets_pkey PRIMARY KEY (id);


--
-- Name: objects objects_bucket_id_name_key; Type: CONSTRAINT; Schema: storage; Owner: -
--

ALTER TABLE ONLY storage.objects
    ADD CONSTRAINT objects_bucket_id_name_key UNIQUE (bucket_id, name);


--
-- Name: objects objects_pkey; Type: CONSTRAINT; Schema: storage; Owner: -
--

ALTER TABLE ONLY storage.objects
    ADD CONSTRAINT objects_pkey PRIMARY KEY (id);


--
-- Name: abastecimentos_filial_data_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX abastecimentos_filial_data_idx ON public.abastecimentos USING btree (filial_id, data_abastecimento DESC);


--
-- Name: abastecimentos_motorista_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX abastecimentos_motorista_idx ON public.abastecimentos USING btree (motorista_id, data_abastecimento DESC);


--
-- Name: abastecimentos_veiculo_km_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX abastecimentos_veiculo_km_idx ON public.abastecimentos USING btree (veiculo_id, km DESC);


--
-- Name: checklists_filial_data_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX checklists_filial_data_idx ON public.checklists USING btree (filial_id, data_envio DESC);


--
-- Name: checklists_filial_tipo_data_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX checklists_filial_tipo_data_idx ON public.checklists USING btree (filial_id, tipo, data_envio DESC);


--
-- Name: checklists_motorista_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX checklists_motorista_idx ON public.checklists USING btree (motorista_id);


--
-- Name: checklists_veiculo_data_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX checklists_veiculo_data_idx ON public.checklists USING btree (veiculo_id, data_envio DESC);


--
-- Name: checklists_veiculo_tipo_data_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX checklists_veiculo_tipo_data_idx ON public.checklists USING btree (veiculo_id, tipo, data_envio DESC);


--
-- Name: liberacoes_diarias_filial_dia_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX liberacoes_diarias_filial_dia_idx ON public.liberacoes_diarias USING btree (filial_id, dia);


--
-- Name: manutencoes_abertas_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX manutencoes_abertas_idx ON public.manutencoes USING btree (veiculo_id) WHERE (situacao = 'aberta'::public.manutencao_situacao);


--
-- Name: manutencoes_checklist_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX manutencoes_checklist_idx ON public.manutencoes USING btree (checklist_id) WHERE (checklist_id IS NOT NULL);


--
-- Name: manutencoes_filial_data_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX manutencoes_filial_data_idx ON public.manutencoes USING btree (filial_id, data_manutencao DESC);


--
-- Name: manutencoes_veiculo_data_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX manutencoes_veiculo_data_idx ON public.manutencoes USING btree (veiculo_id, data_manutencao DESC);


--
-- Name: motoristas_filial_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX motoristas_filial_idx ON public.motoristas USING btree (filial_id);


--
-- Name: profiles_filial_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX profiles_filial_idx ON public.profiles USING btree (filial_id);


--
-- Name: push_dispositivos_user_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX push_dispositivos_user_idx ON public.push_dispositivos USING btree (user_id);


--
-- Name: veiculo_bloqueios_filial_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX veiculo_bloqueios_filial_idx ON public.veiculo_bloqueios USING btree (filial_id, bloqueado_em DESC);


--
-- Name: veiculo_bloqueios_um_aberto; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX veiculo_bloqueios_um_aberto ON public.veiculo_bloqueios USING btree (veiculo_id) WHERE (liberado_em IS NULL);


--
-- Name: veiculos_filial_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX veiculos_filial_idx ON public.veiculos USING btree (filial_id);


--
-- Name: veiculos_motorista_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX veiculos_motorista_idx ON public.veiculos USING btree (motorista_id);


--
-- Name: abastecimentos abastecimentos_atualiza_km; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER abastecimentos_atualiza_km AFTER INSERT ON public.abastecimentos FOR EACH ROW EXECUTE FUNCTION private.abastecimento_atualiza_km();


--
-- Name: checklist_modelo checklist_modelo_somente_diario; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER checklist_modelo_somente_diario BEFORE INSERT ON public.checklist_modelo FOR EACH ROW EXECUTE FUNCTION public.somente_checklist_diario();


--
-- Name: checklists checklists_atualiza_km; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER checklists_atualiza_km AFTER INSERT ON public.checklists FOR EACH ROW EXECUTE FUNCTION private.checklist_atualiza_km();


--
-- Name: checklists checklists_avaria_critica; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER checklists_avaria_critica AFTER INSERT ON public.checklists DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION private.checklist_avaria_critica();


--
-- Name: checklists checklists_somente_diario; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER checklists_somente_diario BEFORE INSERT ON public.checklists FOR EACH ROW EXECUTE FUNCTION public.somente_checklist_diario();


--
-- Name: manutencoes manutencoes_libera_veiculo; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER manutencoes_libera_veiculo AFTER UPDATE OF situacao ON public.manutencoes FOR EACH ROW WHEN (((old.situacao = 'aberta'::public.manutencao_situacao) AND (new.situacao = 'concluida'::public.manutencao_situacao))) EXECUTE FUNCTION private.manutencao_libera_veiculo();


--
-- Name: manutencoes manutencoes_situacao; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER manutencoes_situacao BEFORE UPDATE OF situacao ON public.manutencoes FOR EACH ROW EXECUTE FUNCTION private.manutencao_situacao();


--
-- Name: motoristas motoristas_protege_acesso; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER motoristas_protege_acesso BEFORE INSERT OR UPDATE OF user_id ON public.motoristas FOR EACH ROW EXECUTE FUNCTION private.motoristas_protege_acesso();


--
-- Name: motoristas motoristas_sincroniza_perfil; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER motoristas_sincroniza_perfil AFTER UPDATE OF nome, filial_id ON public.motoristas FOR EACH ROW EXECUTE FUNCTION private.motoristas_sincroniza_perfil();


--
-- Name: profiles profiles_protege_autor_checklist; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER profiles_protege_autor_checklist BEFORE DELETE ON public.profiles FOR EACH ROW EXECUTE FUNCTION private.protege_autor_checklist();


--
-- Name: abastecimentos abastecimentos_filial_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.abastecimentos
    ADD CONSTRAINT abastecimentos_filial_fk FOREIGN KEY (filial_id) REFERENCES public.filiais(id) ON DELETE RESTRICT;


--
-- Name: abastecimentos abastecimentos_motorista_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.abastecimentos
    ADD CONSTRAINT abastecimentos_motorista_fk FOREIGN KEY (motorista_id, filial_id) REFERENCES public.motoristas(id, filial_id);


--
-- Name: abastecimentos abastecimentos_registrado_por_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.abastecimentos
    ADD CONSTRAINT abastecimentos_registrado_por_fkey FOREIGN KEY (registrado_por) REFERENCES public.profiles(id) ON DELETE SET NULL;


--
-- Name: abastecimentos abastecimentos_veiculo_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.abastecimentos
    ADD CONSTRAINT abastecimentos_veiculo_fk FOREIGN KEY (veiculo_id, filial_id) REFERENCES public.veiculos(id, filial_id);


--
-- Name: checklist_fotos checklist_fotos_checklist_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.checklist_fotos
    ADD CONSTRAINT checklist_fotos_checklist_id_fkey FOREIGN KEY (checklist_id) REFERENCES public.checklists(id) ON DELETE CASCADE;


--
-- Name: checklist_fotos checklist_fotos_item_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.checklist_fotos
    ADD CONSTRAINT checklist_fotos_item_fk FOREIGN KEY (categoria_foto) REFERENCES public.checklist_itens(codigo) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: checklist_modelo checklist_modelo_item_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.checklist_modelo
    ADD CONSTRAINT checklist_modelo_item_fkey FOREIGN KEY (item) REFERENCES public.checklist_itens(codigo) ON UPDATE CASCADE ON DELETE CASCADE;


--
-- Name: checklist_rascunhos checklist_rascunhos_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.checklist_rascunhos
    ADD CONSTRAINT checklist_rascunhos_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: checklists checklists_filial_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.checklists
    ADD CONSTRAINT checklists_filial_fk FOREIGN KEY (filial_id) REFERENCES public.filiais(id) ON DELETE RESTRICT;


--
-- Name: checklists checklists_motorista_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.checklists
    ADD CONSTRAINT checklists_motorista_fk FOREIGN KEY (motorista_id, filial_id) REFERENCES public.motoristas(id, filial_id);


--
-- Name: checklists checklists_supervisor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.checklists
    ADD CONSTRAINT checklists_supervisor_id_fkey FOREIGN KEY (supervisor_id) REFERENCES public.profiles(id) ON DELETE SET NULL;


--
-- Name: checklists checklists_veiculo_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.checklists
    ADD CONSTRAINT checklists_veiculo_fk FOREIGN KEY (veiculo_id, filial_id) REFERENCES public.veiculos(id, filial_id);


--
-- Name: liberacoes_diarias liberacoes_diarias_decidido_por_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.liberacoes_diarias
    ADD CONSTRAINT liberacoes_diarias_decidido_por_fkey FOREIGN KEY (decidido_por) REFERENCES public.profiles(id) ON DELETE SET NULL;


--
-- Name: liberacoes_diarias liberacoes_diarias_veiculo_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.liberacoes_diarias
    ADD CONSTRAINT liberacoes_diarias_veiculo_fk FOREIGN KEY (veiculo_id, filial_id) REFERENCES public.veiculos(id, filial_id) ON DELETE CASCADE;


--
-- Name: manutencoes manutencoes_checklist_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.manutencoes
    ADD CONSTRAINT manutencoes_checklist_id_fkey FOREIGN KEY (checklist_id) REFERENCES public.checklists(id) ON DELETE SET NULL;


--
-- Name: manutencoes manutencoes_concluida_por_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.manutencoes
    ADD CONSTRAINT manutencoes_concluida_por_fkey FOREIGN KEY (concluida_por) REFERENCES public.profiles(id) ON DELETE SET NULL;


--
-- Name: manutencoes manutencoes_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.manutencoes
    ADD CONSTRAINT manutencoes_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.profiles(id) ON DELETE SET NULL;


--
-- Name: manutencoes manutencoes_filial_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.manutencoes
    ADD CONSTRAINT manutencoes_filial_fk FOREIGN KEY (filial_id) REFERENCES public.filiais(id) ON DELETE RESTRICT;


--
-- Name: manutencoes manutencoes_veiculo_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.manutencoes
    ADD CONSTRAINT manutencoes_veiculo_fk FOREIGN KEY (veiculo_id, filial_id) REFERENCES public.veiculos(id, filial_id);


--
-- Name: motoristas motoristas_filial_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.motoristas
    ADD CONSTRAINT motoristas_filial_id_fkey FOREIGN KEY (filial_id) REFERENCES public.filiais(id) ON DELETE RESTRICT;


--
-- Name: motoristas motoristas_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.motoristas
    ADD CONSTRAINT motoristas_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.profiles(id) ON DELETE SET NULL;


--
-- Name: profiles profiles_filial_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.profiles
    ADD CONSTRAINT profiles_filial_id_fkey FOREIGN KEY (filial_id) REFERENCES public.filiais(id) ON DELETE RESTRICT;


--
-- Name: profiles profiles_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.profiles
    ADD CONSTRAINT profiles_id_fkey FOREIGN KEY (id) REFERENCES auth.users(id) ON DELETE CASCADE;


--
-- Name: push_dispositivos push_dispositivos_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.push_dispositivos
    ADD CONSTRAINT push_dispositivos_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: veiculo_bloqueios veiculo_bloqueios_checklist_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.veiculo_bloqueios
    ADD CONSTRAINT veiculo_bloqueios_checklist_id_fkey FOREIGN KEY (checklist_id) REFERENCES public.checklists(id) ON DELETE SET NULL;


--
-- Name: veiculo_bloqueios veiculo_bloqueios_liberado_por_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.veiculo_bloqueios
    ADD CONSTRAINT veiculo_bloqueios_liberado_por_fkey FOREIGN KEY (liberado_por) REFERENCES public.profiles(id) ON DELETE SET NULL;


--
-- Name: veiculo_bloqueios veiculo_bloqueios_manutencao_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.veiculo_bloqueios
    ADD CONSTRAINT veiculo_bloqueios_manutencao_id_fkey FOREIGN KEY (manutencao_id) REFERENCES public.manutencoes(id) ON DELETE SET NULL;


--
-- Name: veiculo_bloqueios veiculo_bloqueios_veiculo_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.veiculo_bloqueios
    ADD CONSTRAINT veiculo_bloqueios_veiculo_fk FOREIGN KEY (veiculo_id, filial_id) REFERENCES public.veiculos(id, filial_id) ON DELETE CASCADE;


--
-- Name: veiculos veiculos_filial_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.veiculos
    ADD CONSTRAINT veiculos_filial_id_fkey FOREIGN KEY (filial_id) REFERENCES public.filiais(id) ON DELETE RESTRICT;


--
-- Name: veiculos veiculos_motorista_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.veiculos
    ADD CONSTRAINT veiculos_motorista_fk FOREIGN KEY (motorista_id, filial_id) REFERENCES public.motoristas(id, filial_id) ON DELETE SET NULL (motorista_id);


--
-- Name: objects objects_bucket_id_fkey; Type: FK CONSTRAINT; Schema: storage; Owner: -
--

ALTER TABLE ONLY storage.objects
    ADD CONSTRAINT objects_bucket_id_fkey FOREIGN KEY (bucket_id) REFERENCES storage.buckets(id);


--
-- Name: abastecimentos; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.abastecimentos ENABLE ROW LEVEL SECURITY;

--
-- Name: abastecimentos abastecimentos_admin_delete; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY abastecimentos_admin_delete ON public.abastecimentos FOR DELETE TO authenticated USING (( SELECT private.is_admin() AS is_admin));


--
-- Name: abastecimentos abastecimentos_admin_update; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY abastecimentos_admin_update ON public.abastecimentos FOR UPDATE TO authenticated USING (( SELECT private.is_admin() AS is_admin)) WITH CHECK (( SELECT private.is_admin() AS is_admin));


--
-- Name: abastecimentos abastecimentos_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY abastecimentos_insert ON public.abastecimentos FOR INSERT TO authenticated WITH CHECK (((registrado_por = ( SELECT auth.uid() AS uid)) AND (( SELECT private.is_admin() AS is_admin) OR (filial_id = ( SELECT private.my_filial_id() AS my_filial_id)) OR ((motorista_id = ( SELECT private.meu_motorista_id() AS meu_motorista_id)) AND (ARRAY[veiculo_id] <@ ( SELECT private.meus_veiculos() AS meus_veiculos))))));


--
-- Name: abastecimentos abastecimentos_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY abastecimentos_select ON public.abastecimentos FOR SELECT TO authenticated USING ((( SELECT private.is_admin() AS is_admin) OR (filial_id = ( SELECT private.my_filial_id() AS my_filial_id)) OR (motorista_id = ( SELECT private.meu_motorista_id() AS meu_motorista_id))));


--
-- Name: checklist_fotos; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.checklist_fotos ENABLE ROW LEVEL SECURITY;

--
-- Name: checklist_fotos checklist_fotos_admin_delete; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY checklist_fotos_admin_delete ON public.checklist_fotos FOR DELETE TO authenticated USING (( SELECT private.is_admin() AS is_admin));


--
-- Name: checklist_fotos checklist_fotos_admin_update; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY checklist_fotos_admin_update ON public.checklist_fotos FOR UPDATE TO authenticated USING (( SELECT private.is_admin() AS is_admin)) WITH CHECK (( SELECT private.is_admin() AS is_admin));


--
-- Name: checklist_fotos checklist_fotos_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY checklist_fotos_insert ON public.checklist_fotos FOR INSERT TO authenticated WITH CHECK ((EXISTS ( SELECT 1
   FROM public.checklists c
  WHERE (c.id = checklist_fotos.checklist_id))));


--
-- Name: checklist_fotos checklist_fotos_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY checklist_fotos_select ON public.checklist_fotos FOR SELECT TO authenticated USING ((EXISTS ( SELECT 1
   FROM public.checklists c
  WHERE (c.id = checklist_fotos.checklist_id))));


--
-- Name: checklist_itens; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.checklist_itens ENABLE ROW LEVEL SECURITY;

--
-- Name: checklist_itens checklist_itens_admin_delete; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY checklist_itens_admin_delete ON public.checklist_itens FOR DELETE TO authenticated USING (( SELECT private.is_admin() AS is_admin));


--
-- Name: checklist_itens checklist_itens_admin_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY checklist_itens_admin_insert ON public.checklist_itens FOR INSERT TO authenticated WITH CHECK (( SELECT private.is_admin() AS is_admin));


--
-- Name: checklist_itens checklist_itens_admin_update; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY checklist_itens_admin_update ON public.checklist_itens FOR UPDATE TO authenticated USING (( SELECT private.is_admin() AS is_admin)) WITH CHECK (( SELECT private.is_admin() AS is_admin));


--
-- Name: checklist_itens checklist_itens_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY checklist_itens_select ON public.checklist_itens FOR SELECT TO authenticated USING (true);


--
-- Name: checklist_modelo; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.checklist_modelo ENABLE ROW LEVEL SECURITY;

--
-- Name: checklist_modelo checklist_modelo_admin_delete; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY checklist_modelo_admin_delete ON public.checklist_modelo FOR DELETE TO authenticated USING (( SELECT private.is_admin() AS is_admin));


--
-- Name: checklist_modelo checklist_modelo_admin_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY checklist_modelo_admin_insert ON public.checklist_modelo FOR INSERT TO authenticated WITH CHECK (( SELECT private.is_admin() AS is_admin));


--
-- Name: checklist_modelo checklist_modelo_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY checklist_modelo_select ON public.checklist_modelo FOR SELECT TO authenticated USING (true);


--
-- Name: checklist_rascunhos; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.checklist_rascunhos ENABLE ROW LEVEL SECURITY;

--
-- Name: checklists; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.checklists ENABLE ROW LEVEL SECURITY;

--
-- Name: checklists checklists_admin_delete; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY checklists_admin_delete ON public.checklists FOR DELETE TO authenticated USING (( SELECT private.is_admin() AS is_admin));


--
-- Name: checklists checklists_admin_update; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY checklists_admin_update ON public.checklists FOR UPDATE TO authenticated USING (( SELECT private.is_admin() AS is_admin)) WITH CHECK (( SELECT private.is_admin() AS is_admin));


--
-- Name: checklists checklists_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY checklists_insert ON public.checklists FOR INSERT TO authenticated WITH CHECK (((supervisor_id = ( SELECT auth.uid() AS uid)) AND (( SELECT private.is_admin() AS is_admin) OR (filial_id = ( SELECT private.my_filial_id() AS my_filial_id)))));


--
-- Name: checklists checklists_insert_motorista; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY checklists_insert_motorista ON public.checklists FOR INSERT TO authenticated WITH CHECK (((supervisor_id = ( SELECT auth.uid() AS uid)) AND (motorista_id = ( SELECT private.meu_motorista_id() AS meu_motorista_id)) AND (ARRAY[veiculo_id] <@ ( SELECT private.meus_veiculos() AS meus_veiculos))));


--
-- Name: checklists checklists_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY checklists_select ON public.checklists FOR SELECT TO authenticated USING ((( SELECT private.is_admin() AS is_admin) OR (filial_id = ( SELECT private.my_filial_id() AS my_filial_id))));


--
-- Name: checklists checklists_select_motorista; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY checklists_select_motorista ON public.checklists FOR SELECT TO authenticated USING ((motorista_id = ( SELECT private.meu_motorista_id() AS meu_motorista_id)));


--
-- Name: filiais; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.filiais ENABLE ROW LEVEL SECURITY;

--
-- Name: filiais filiais_admin_delete; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY filiais_admin_delete ON public.filiais FOR DELETE TO authenticated USING (( SELECT private.is_admin() AS is_admin));


--
-- Name: filiais filiais_admin_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY filiais_admin_insert ON public.filiais FOR INSERT TO authenticated WITH CHECK (( SELECT private.is_admin() AS is_admin));


--
-- Name: filiais filiais_admin_update; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY filiais_admin_update ON public.filiais FOR UPDATE TO authenticated USING (( SELECT private.is_admin() AS is_admin)) WITH CHECK (( SELECT private.is_admin() AS is_admin));


--
-- Name: filiais filiais_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY filiais_select ON public.filiais FOR SELECT TO authenticated USING ((( SELECT private.is_admin() AS is_admin) OR (id = ( SELECT private.my_filial_id() AS my_filial_id))));


--
-- Name: filiais filiais_select_motorista; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY filiais_select_motorista ON public.filiais FOR SELECT TO authenticated USING ((id = ( SELECT private.minha_filial_motorista() AS minha_filial_motorista)));


--
-- Name: liberacoes_diarias; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.liberacoes_diarias ENABLE ROW LEVEL SECURITY;

--
-- Name: liberacoes_diarias liberacoes_diarias_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY liberacoes_diarias_select ON public.liberacoes_diarias FOR SELECT TO authenticated USING ((( SELECT private.is_admin() AS is_admin) OR (filial_id = ( SELECT private.my_filial_id() AS my_filial_id)) OR (ARRAY[veiculo_id] <@ ( SELECT private.meus_veiculos() AS meus_veiculos))));


--
-- Name: manutencoes; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.manutencoes ENABLE ROW LEVEL SECURITY;

--
-- Name: manutencoes manutencoes_admin_delete; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY manutencoes_admin_delete ON public.manutencoes FOR DELETE TO authenticated USING (( SELECT private.is_admin() AS is_admin));


--
-- Name: manutencoes manutencoes_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY manutencoes_insert ON public.manutencoes FOR INSERT TO authenticated WITH CHECK ((( SELECT private.is_admin() AS is_admin) OR (filial_id = ( SELECT private.my_filial_id() AS my_filial_id))));


--
-- Name: manutencoes manutencoes_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY manutencoes_select ON public.manutencoes FOR SELECT TO authenticated USING ((( SELECT private.is_admin() AS is_admin) OR (filial_id = ( SELECT private.my_filial_id() AS my_filial_id))));


--
-- Name: manutencoes manutencoes_update; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY manutencoes_update ON public.manutencoes FOR UPDATE TO authenticated USING ((( SELECT private.is_admin() AS is_admin) OR (filial_id = ( SELECT private.my_filial_id() AS my_filial_id)))) WITH CHECK ((( SELECT private.is_admin() AS is_admin) OR (filial_id = ( SELECT private.my_filial_id() AS my_filial_id))));


--
-- Name: motoristas; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.motoristas ENABLE ROW LEVEL SECURITY;

--
-- Name: motoristas motoristas_admin_delete; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY motoristas_admin_delete ON public.motoristas FOR DELETE TO authenticated USING (( SELECT private.is_admin() AS is_admin));


--
-- Name: motoristas motoristas_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY motoristas_insert ON public.motoristas FOR INSERT TO authenticated WITH CHECK ((( SELECT private.is_admin() AS is_admin) OR (filial_id = ( SELECT private.my_filial_id() AS my_filial_id))));


--
-- Name: motoristas motoristas_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY motoristas_select ON public.motoristas FOR SELECT TO authenticated USING ((( SELECT private.is_admin() AS is_admin) OR (filial_id = ( SELECT private.my_filial_id() AS my_filial_id))));


--
-- Name: motoristas motoristas_select_proprio; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY motoristas_select_proprio ON public.motoristas FOR SELECT TO authenticated USING ((id = ( SELECT private.meu_motorista_id() AS meu_motorista_id)));


--
-- Name: motoristas motoristas_update; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY motoristas_update ON public.motoristas FOR UPDATE TO authenticated USING ((( SELECT private.is_admin() AS is_admin) OR (filial_id = ( SELECT private.my_filial_id() AS my_filial_id)))) WITH CHECK ((( SELECT private.is_admin() AS is_admin) OR (filial_id = ( SELECT private.my_filial_id() AS my_filial_id))));


--
-- Name: profiles; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;

--
-- Name: profiles profiles_admin_delete; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY profiles_admin_delete ON public.profiles FOR DELETE TO authenticated USING (( SELECT private.is_admin() AS is_admin));


--
-- Name: profiles profiles_admin_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY profiles_admin_insert ON public.profiles FOR INSERT TO authenticated WITH CHECK (( SELECT private.is_admin() AS is_admin));


--
-- Name: profiles profiles_admin_update; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY profiles_admin_update ON public.profiles FOR UPDATE TO authenticated USING (( SELECT private.is_admin() AS is_admin)) WITH CHECK (( SELECT private.is_admin() AS is_admin));


--
-- Name: profiles profiles_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY profiles_select ON public.profiles FOR SELECT TO authenticated USING ((( SELECT private.is_admin() AS is_admin) OR (id = ( SELECT auth.uid() AS uid)) OR ((filial_id IS NOT NULL) AND (filial_id = ( SELECT private.my_filial_id() AS my_filial_id)))));


--
-- Name: push_disparos; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.push_disparos ENABLE ROW LEVEL SECURITY;

--
-- Name: push_dispositivos; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.push_dispositivos ENABLE ROW LEVEL SECURITY;

--
-- Name: checklist_rascunhos rascunhos_dono; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY rascunhos_dono ON public.checklist_rascunhos TO authenticated USING ((user_id = ( SELECT auth.uid() AS uid))) WITH CHECK ((user_id = ( SELECT auth.uid() AS uid)));


--
-- Name: veiculo_bloqueios; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.veiculo_bloqueios ENABLE ROW LEVEL SECURITY;

--
-- Name: veiculo_bloqueios veiculo_bloqueios_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY veiculo_bloqueios_select ON public.veiculo_bloqueios FOR SELECT TO authenticated USING ((( SELECT private.is_admin() AS is_admin) OR (filial_id = ( SELECT private.my_filial_id() AS my_filial_id)) OR (ARRAY[veiculo_id] <@ ( SELECT private.meus_veiculos() AS meus_veiculos))));


--
-- Name: veiculos; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.veiculos ENABLE ROW LEVEL SECURITY;

--
-- Name: veiculos veiculos_admin_delete; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY veiculos_admin_delete ON public.veiculos FOR DELETE TO authenticated USING (( SELECT private.is_admin() AS is_admin));


--
-- Name: veiculos veiculos_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY veiculos_insert ON public.veiculos FOR INSERT TO authenticated WITH CHECK ((( SELECT private.is_admin() AS is_admin) OR (filial_id = ( SELECT private.my_filial_id() AS my_filial_id))));


--
-- Name: veiculos veiculos_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY veiculos_select ON public.veiculos FOR SELECT TO authenticated USING ((( SELECT private.is_admin() AS is_admin) OR (filial_id = ( SELECT private.my_filial_id() AS my_filial_id))));


--
-- Name: veiculos veiculos_select_motorista; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY veiculos_select_motorista ON public.veiculos FOR SELECT TO authenticated USING ((motorista_id = ( SELECT private.meu_motorista_id() AS meu_motorista_id)));


--
-- Name: veiculos veiculos_update; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY veiculos_update ON public.veiculos FOR UPDATE TO authenticated USING ((( SELECT private.is_admin() AS is_admin) OR (filial_id = ( SELECT private.my_filial_id() AS my_filial_id)))) WITH CHECK ((( SELECT private.is_admin() AS is_admin) OR (filial_id = ( SELECT private.my_filial_id() AS my_filial_id))));


--
-- Name: objects cadastros_storage_admin_delete; Type: POLICY; Schema: storage; Owner: -
--

CREATE POLICY cadastros_storage_admin_delete ON storage.objects FOR DELETE TO authenticated USING (((bucket_id = ANY (ARRAY['motoristas'::text, 'abastecimentos'::text])) AND ( SELECT private.is_admin() AS is_admin)));


--
-- Name: objects cadastros_storage_insert; Type: POLICY; Schema: storage; Owner: -
--

CREATE POLICY cadastros_storage_insert ON storage.objects FOR INSERT TO authenticated WITH CHECK (((bucket_id = ANY (ARRAY['motoristas'::text, 'abastecimentos'::text])) AND (( SELECT private.is_admin() AS is_admin) OR ((storage.foldername(name))[1] = (( SELECT private.my_filial_id() AS my_filial_id))::text))));


--
-- Name: objects cadastros_storage_select; Type: POLICY; Schema: storage; Owner: -
--

CREATE POLICY cadastros_storage_select ON storage.objects FOR SELECT TO authenticated USING (((bucket_id = ANY (ARRAY['motoristas'::text, 'abastecimentos'::text])) AND (( SELECT private.is_admin() AS is_admin) OR ((storage.foldername(name))[1] = (( SELECT private.my_filial_id() AS my_filial_id))::text))));


--
-- Name: objects cadastros_storage_update; Type: POLICY; Schema: storage; Owner: -
--

CREATE POLICY cadastros_storage_update ON storage.objects FOR UPDATE TO authenticated USING (((bucket_id = ANY (ARRAY['motoristas'::text, 'abastecimentos'::text])) AND (( SELECT private.is_admin() AS is_admin) OR ((storage.foldername(name))[1] = (( SELECT private.my_filial_id() AS my_filial_id))::text)))) WITH CHECK (((bucket_id = ANY (ARRAY['motoristas'::text, 'abastecimentos'::text])) AND (( SELECT private.is_admin() AS is_admin) OR ((storage.foldername(name))[1] = (( SELECT private.my_filial_id() AS my_filial_id))::text))));


--
-- Name: objects checklists_storage_motorista_insert; Type: POLICY; Schema: storage; Owner: -
--

CREATE POLICY checklists_storage_motorista_insert ON storage.objects FOR INSERT TO authenticated WITH CHECK (((bucket_id = 'checklists'::text) AND private.motorista_pode_enviar_checklist(name)));


--
-- Name: objects checklists_storage_motorista_select; Type: POLICY; Schema: storage; Owner: -
--

CREATE POLICY checklists_storage_motorista_select ON storage.objects FOR SELECT TO authenticated USING (((bucket_id = 'checklists'::text) AND (( SELECT private.meu_motorista_id() AS meu_motorista_id) IS NOT NULL) AND ((owner_id = (( SELECT auth.uid() AS uid))::text) OR private.motorista_ve_checklist(name))));


--
-- Name: objects checklists_storage_motorista_update; Type: POLICY; Schema: storage; Owner: -
--

CREATE POLICY checklists_storage_motorista_update ON storage.objects FOR UPDATE TO authenticated USING (((bucket_id = 'checklists'::text) AND (owner_id = (( SELECT auth.uid() AS uid))::text) AND private.motorista_pode_enviar_checklist(name))) WITH CHECK (((bucket_id = 'checklists'::text) AND (owner_id = (( SELECT auth.uid() AS uid))::text) AND private.motorista_pode_enviar_checklist(name)));


--
-- Name: objects frota_storage_admin_delete; Type: POLICY; Schema: storage; Owner: -
--

CREATE POLICY frota_storage_admin_delete ON storage.objects FOR DELETE TO authenticated USING (((bucket_id = ANY (ARRAY['veiculos'::text, 'checklists'::text])) AND ( SELECT private.is_admin() AS is_admin)));


--
-- Name: objects frota_storage_insert; Type: POLICY; Schema: storage; Owner: -
--

CREATE POLICY frota_storage_insert ON storage.objects FOR INSERT TO authenticated WITH CHECK (((bucket_id = ANY (ARRAY['veiculos'::text, 'checklists'::text])) AND (( SELECT private.is_admin() AS is_admin) OR ((storage.foldername(name))[1] = (( SELECT private.my_filial_id() AS my_filial_id))::text))));


--
-- Name: objects frota_storage_select; Type: POLICY; Schema: storage; Owner: -
--

CREATE POLICY frota_storage_select ON storage.objects FOR SELECT TO authenticated USING (((bucket_id = ANY (ARRAY['veiculos'::text, 'checklists'::text])) AND (( SELECT private.is_admin() AS is_admin) OR ((storage.foldername(name))[1] = (( SELECT private.my_filial_id() AS my_filial_id))::text))));


--
-- Name: objects frota_storage_update; Type: POLICY; Schema: storage; Owner: -
--

CREATE POLICY frota_storage_update ON storage.objects FOR UPDATE TO authenticated USING (((bucket_id = ANY (ARRAY['veiculos'::text, 'checklists'::text])) AND (( SELECT private.is_admin() AS is_admin) OR ((storage.foldername(name))[1] = (( SELECT private.my_filial_id() AS my_filial_id))::text)))) WITH CHECK (((bucket_id = ANY (ARRAY['veiculos'::text, 'checklists'::text])) AND (( SELECT private.is_admin() AS is_admin) OR ((storage.foldername(name))[1] = (( SELECT private.my_filial_id() AS my_filial_id))::text))));


--
-- Name: objects motorista_storage_insert; Type: POLICY; Schema: storage; Owner: -
--

CREATE POLICY motorista_storage_insert ON storage.objects FOR INSERT TO authenticated WITH CHECK (((bucket_id = 'abastecimentos'::text) AND private.motorista_pode_enviar(name)));


--
-- Name: objects motorista_storage_select; Type: POLICY; Schema: storage; Owner: -
--

CREATE POLICY motorista_storage_select ON storage.objects FOR SELECT TO authenticated USING (private.motorista_pode_ler(bucket_id, name));


--
-- Name: objects; Type: ROW SECURITY; Schema: storage; Owner: -
--

ALTER TABLE storage.objects ENABLE ROW LEVEL SECURITY;

--
-- Name: objects perfis_storage_delete; Type: POLICY; Schema: storage; Owner: -
--

CREATE POLICY perfis_storage_delete ON storage.objects FOR DELETE TO authenticated USING (((bucket_id = 'perfis'::text) AND ((storage.foldername(name))[1] = (( SELECT auth.uid() AS uid))::text)));


--
-- Name: objects perfis_storage_insert; Type: POLICY; Schema: storage; Owner: -
--

CREATE POLICY perfis_storage_insert ON storage.objects FOR INSERT TO authenticated WITH CHECK (((bucket_id = 'perfis'::text) AND ((storage.foldername(name))[1] = (( SELECT auth.uid() AS uid))::text)));


--
-- Name: objects perfis_storage_select; Type: POLICY; Schema: storage; Owner: -
--

CREATE POLICY perfis_storage_select ON storage.objects FOR SELECT TO authenticated USING (((bucket_id = 'perfis'::text) AND (((storage.foldername(name))[1] = (( SELECT auth.uid() AS uid))::text) OR ( SELECT private.is_admin() AS is_admin))));


--
-- Name: objects perfis_storage_update; Type: POLICY; Schema: storage; Owner: -
--

CREATE POLICY perfis_storage_update ON storage.objects FOR UPDATE TO authenticated USING (((bucket_id = 'perfis'::text) AND ((storage.foldername(name))[1] = (( SELECT auth.uid() AS uid))::text))) WITH CHECK (((bucket_id = 'perfis'::text) AND ((storage.foldername(name))[1] = (( SELECT auth.uid() AS uid))::text)));


--
-- Name: SCHEMA auth; Type: ACL; Schema: -; Owner: -
--

GRANT USAGE ON SCHEMA auth TO anon;
GRANT USAGE ON SCHEMA auth TO authenticated;
GRANT USAGE ON SCHEMA auth TO service_role;


--
-- Name: SCHEMA private; Type: ACL; Schema: -; Owner: -
--

GRANT USAGE ON SCHEMA private TO authenticated;
GRANT USAGE ON SCHEMA private TO service_role;


--
-- Name: SCHEMA public; Type: ACL; Schema: -; Owner: -
--

GRANT USAGE ON SCHEMA public TO anon;
GRANT USAGE ON SCHEMA public TO authenticated;
GRANT USAGE ON SCHEMA public TO service_role;


--
-- Name: SCHEMA storage; Type: ACL; Schema: -; Owner: -
--

GRANT USAGE ON SCHEMA storage TO anon;
GRANT USAGE ON SCHEMA storage TO authenticated;
GRANT USAGE ON SCHEMA storage TO service_role;


--
-- Name: FUNCTION uid(); Type: ACL; Schema: auth; Owner: -
--

GRANT ALL ON FUNCTION auth.uid() TO anon;
GRANT ALL ON FUNCTION auth.uid() TO authenticated;
GRANT ALL ON FUNCTION auth.uid() TO service_role;


--
-- Name: FUNCTION checklist_atualiza_km(); Type: ACL; Schema: private; Owner: -
--

REVOKE ALL ON FUNCTION private.checklist_atualiza_km() FROM PUBLIC;


--
-- Name: FUNCTION checklist_avaria_critica(); Type: ACL; Schema: private; Owner: -
--

REVOKE ALL ON FUNCTION private.checklist_avaria_critica() FROM PUBLIC;


--
-- Name: FUNCTION is_admin(); Type: ACL; Schema: private; Owner: -
--

REVOKE ALL ON FUNCTION private.is_admin() FROM PUBLIC;
GRANT ALL ON FUNCTION private.is_admin() TO authenticated;
GRANT ALL ON FUNCTION private.is_admin() TO service_role;


--
-- Name: FUNCTION manutencao_libera_veiculo(); Type: ACL; Schema: private; Owner: -
--

REVOKE ALL ON FUNCTION private.manutencao_libera_veiculo() FROM PUBLIC;


--
-- Name: FUNCTION manutencao_situacao(); Type: ACL; Schema: private; Owner: -
--

REVOKE ALL ON FUNCTION private.manutencao_situacao() FROM PUBLIC;


--
-- Name: FUNCTION meu_motorista_id(); Type: ACL; Schema: private; Owner: -
--

REVOKE ALL ON FUNCTION private.meu_motorista_id() FROM PUBLIC;
GRANT ALL ON FUNCTION private.meu_motorista_id() TO authenticated;
GRANT ALL ON FUNCTION private.meu_motorista_id() TO service_role;


--
-- Name: FUNCTION meus_veiculos(); Type: ACL; Schema: private; Owner: -
--

REVOKE ALL ON FUNCTION private.meus_veiculos() FROM PUBLIC;
GRANT ALL ON FUNCTION private.meus_veiculos() TO authenticated;
GRANT ALL ON FUNCTION private.meus_veiculos() TO service_role;


--
-- Name: FUNCTION minha_filial_motorista(); Type: ACL; Schema: private; Owner: -
--

REVOKE ALL ON FUNCTION private.minha_filial_motorista() FROM PUBLIC;
GRANT ALL ON FUNCTION private.minha_filial_motorista() TO authenticated;
GRANT ALL ON FUNCTION private.minha_filial_motorista() TO service_role;


--
-- Name: FUNCTION motorista_pode_enviar(p_name text); Type: ACL; Schema: private; Owner: -
--

REVOKE ALL ON FUNCTION private.motorista_pode_enviar(p_name text) FROM PUBLIC;
GRANT ALL ON FUNCTION private.motorista_pode_enviar(p_name text) TO authenticated;
GRANT ALL ON FUNCTION private.motorista_pode_enviar(p_name text) TO service_role;


--
-- Name: FUNCTION motorista_pode_enviar_checklist(p_name text); Type: ACL; Schema: private; Owner: -
--

REVOKE ALL ON FUNCTION private.motorista_pode_enviar_checklist(p_name text) FROM PUBLIC;
GRANT ALL ON FUNCTION private.motorista_pode_enviar_checklist(p_name text) TO authenticated;
GRANT ALL ON FUNCTION private.motorista_pode_enviar_checklist(p_name text) TO service_role;


--
-- Name: FUNCTION motorista_pode_ler(p_bucket text, p_name text); Type: ACL; Schema: private; Owner: -
--

REVOKE ALL ON FUNCTION private.motorista_pode_ler(p_bucket text, p_name text) FROM PUBLIC;
GRANT ALL ON FUNCTION private.motorista_pode_ler(p_bucket text, p_name text) TO authenticated;
GRANT ALL ON FUNCTION private.motorista_pode_ler(p_bucket text, p_name text) TO service_role;


--
-- Name: FUNCTION motorista_ve_checklist(p_name text); Type: ACL; Schema: private; Owner: -
--

REVOKE ALL ON FUNCTION private.motorista_ve_checklist(p_name text) FROM PUBLIC;
GRANT ALL ON FUNCTION private.motorista_ve_checklist(p_name text) TO authenticated;
GRANT ALL ON FUNCTION private.motorista_ve_checklist(p_name text) TO service_role;


--
-- Name: FUNCTION my_filial_id(); Type: ACL; Schema: private; Owner: -
--

REVOKE ALL ON FUNCTION private.my_filial_id() FROM PUBLIC;
GRANT ALL ON FUNCTION private.my_filial_id() TO authenticated;
GRANT ALL ON FUNCTION private.my_filial_id() TO service_role;


--
-- Name: FUNCTION protege_autor_checklist(); Type: ACL; Schema: private; Owner: -
--

REVOKE ALL ON FUNCTION private.protege_autor_checklist() FROM PUBLIC;


--
-- Name: FUNCTION atualizar_meu_perfil(p_nome text, p_avatar_url text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.atualizar_meu_perfil(p_nome text, p_avatar_url text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.atualizar_meu_perfil(p_nome text, p_avatar_url text) TO authenticated;
GRANT ALL ON FUNCTION public.atualizar_meu_perfil(p_nome text, p_avatar_url text) TO service_role;


--
-- Name: FUNCTION decidir_liberacao_diaria(p_veiculo_id uuid, p_liberado boolean, p_observacao text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.decidir_liberacao_diaria(p_veiculo_id uuid, p_liberado boolean, p_observacao text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.decidir_liberacao_diaria(p_veiculo_id uuid, p_liberado boolean, p_observacao text) TO authenticated;
GRANT ALL ON FUNCTION public.decidir_liberacao_diaria(p_veiculo_id uuid, p_liberado boolean, p_observacao text) TO service_role;


--
-- Name: FUNCTION definir_modelo_checklist(p_tipo public.checklist_tipo, p_itens text[]); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.definir_modelo_checklist(p_tipo public.checklist_tipo, p_itens text[]) FROM PUBLIC;
GRANT ALL ON FUNCTION public.definir_modelo_checklist(p_tipo public.checklist_tipo, p_itens text[]) TO authenticated;
GRANT ALL ON FUNCTION public.definir_modelo_checklist(p_tipo public.checklist_tipo, p_itens text[]) TO service_role;


--
-- Name: FUNCTION liberar_veiculo(p_veiculo_id uuid, p_motivo text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.liberar_veiculo(p_veiculo_id uuid, p_motivo text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.liberar_veiculo(p_veiculo_id uuid, p_motivo text) TO authenticated;
GRANT ALL ON FUNCTION public.liberar_veiculo(p_veiculo_id uuid, p_motivo text) TO service_role;


--
-- Name: FUNCTION salvar_checklist(p_id uuid, p_tipo public.checklist_tipo, p_veiculo_id uuid, p_motorista_id uuid, p_observacoes text, p_km integer, p_fotos jsonb, p_respostas jsonb); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.salvar_checklist(p_id uuid, p_tipo public.checklist_tipo, p_veiculo_id uuid, p_motorista_id uuid, p_observacoes text, p_km integer, p_fotos jsonb, p_respostas jsonb) FROM PUBLIC;
GRANT ALL ON FUNCTION public.salvar_checklist(p_id uuid, p_tipo public.checklist_tipo, p_veiculo_id uuid, p_motorista_id uuid, p_observacoes text, p_km integer, p_fotos jsonb, p_respostas jsonb) TO authenticated;
GRANT ALL ON FUNCTION public.salvar_checklist(p_id uuid, p_tipo public.checklist_tipo, p_veiculo_id uuid, p_motorista_id uuid, p_observacoes text, p_km integer, p_fotos jsonb, p_respostas jsonb) TO service_role;


--
-- Name: FUNCTION somente_checklist_diario(); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.somente_checklist_diario() TO anon;
GRANT ALL ON FUNCTION public.somente_checklist_diario() TO authenticated;
GRANT ALL ON FUNCTION public.somente_checklist_diario() TO service_role;


--
-- Name: TABLE users; Type: ACL; Schema: auth; Owner: -
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE auth.users TO service_role;


--
-- Name: TABLE abastecimentos; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.abastecimentos TO authenticated;
GRANT ALL ON TABLE public.abastecimentos TO service_role;


--
-- Name: TABLE checklist_fotos; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.checklist_fotos TO authenticated;
GRANT ALL ON TABLE public.checklist_fotos TO service_role;


--
-- Name: TABLE checklist_itens; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.checklist_itens TO authenticated;
GRANT ALL ON TABLE public.checklist_itens TO service_role;


--
-- Name: TABLE checklist_modelo; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.checklist_modelo TO authenticated;
GRANT ALL ON TABLE public.checklist_modelo TO service_role;


--
-- Name: TABLE checklist_rascunhos; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.checklist_rascunhos TO authenticated;
GRANT ALL ON TABLE public.checklist_rascunhos TO service_role;


--
-- Name: TABLE checklists; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.checklists TO authenticated;
GRANT ALL ON TABLE public.checklists TO service_role;


--
-- Name: TABLE filiais; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.filiais TO authenticated;
GRANT ALL ON TABLE public.filiais TO service_role;


--
-- Name: TABLE liberacoes_diarias; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.liberacoes_diarias TO authenticated;
GRANT ALL ON TABLE public.liberacoes_diarias TO service_role;


--
-- Name: TABLE manutencoes; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.manutencoes TO authenticated;
GRANT ALL ON TABLE public.manutencoes TO service_role;


--
-- Name: TABLE motoristas; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.motoristas TO authenticated;
GRANT ALL ON TABLE public.motoristas TO service_role;


--
-- Name: TABLE profiles; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.profiles TO authenticated;
GRANT ALL ON TABLE public.profiles TO service_role;


--
-- Name: TABLE push_disparos; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.push_disparos TO service_role;


--
-- Name: TABLE push_dispositivos; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.push_dispositivos TO service_role;


--
-- Name: TABLE veiculo_bloqueios; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.veiculo_bloqueios TO authenticated;
GRANT ALL ON TABLE public.veiculo_bloqueios TO service_role;


--
-- Name: TABLE veiculos; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.veiculos TO authenticated;
GRANT ALL ON TABLE public.veiculos TO service_role;


--
-- Name: TABLE vw_veiculos_painel; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.vw_veiculos_painel TO authenticated;
GRANT ALL ON TABLE public.vw_veiculos_painel TO service_role;


--
-- Name: TABLE buckets; Type: ACL; Schema: storage; Owner: -
--

GRANT ALL ON TABLE storage.buckets TO authenticated;
GRANT ALL ON TABLE storage.buckets TO service_role;


--
-- Name: TABLE objects; Type: ACL; Schema: storage; Owner: -
--

GRANT ALL ON TABLE storage.objects TO authenticated;
GRANT ALL ON TABLE storage.objects TO service_role;


--
-- Name: DEFAULT PRIVILEGES FOR SEQUENCES; Type: DEFAULT ACL; Schema: public; Owner: -
--

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON SEQUENCES TO anon;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON SEQUENCES TO authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON SEQUENCES TO service_role;


--
-- Name: DEFAULT PRIVILEGES FOR FUNCTIONS; Type: DEFAULT ACL; Schema: public; Owner: -
--

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON FUNCTIONS TO anon;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON FUNCTIONS TO authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON FUNCTIONS TO service_role;


--
-- Name: DEFAULT PRIVILEGES FOR TABLES; Type: DEFAULT ACL; Schema: public; Owner: -
--

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON TABLES TO anon;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON TABLES TO authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON TABLES TO service_role;


--
-- PostgreSQL database dump complete
--


