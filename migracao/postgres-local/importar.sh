#!/usr/bin/env bash
# =============================================================================
# Importa a exportação (migracao/exportar.sh) num PostgreSQL PURO do servidor da empresa.
#
#   bash migracao/postgres-local/importar.sh <pasta-da-exportacao> <url-do-banco-novo>
#   ex.: bash migracao/postgres-local/importar.sh ~/frotas-exportacao-20261127-1400 \
#          postgresql://postgres:SENHA@localhost:5432/frotas
#
# Precisa: psql 15+ nesta máquina, banco NOVO e vazio (createdb frotas) e um usuário
# superusuário (para desligar os triggers durante a carga dos dados).
#
# O que faz:
#   1. 00-plataforma.sql: papéis, auth.users, auth.uid(), storage.* (o que o Supabase fornecia)
#   2. as migrations do código, em ordem (a mesma estrutura do banco em produção)
#   3. esvazia as tabelas (as migrations inserem o catálogo padrão) e carrega os dados exportados
#   4. usuários de login (com o hash bcrypt da senha) e o índice dos arquivos
#   5. confere as contagens com as da exportação
# Tudo numa transação por etapa: se uma etapa falhar, nada dela fica pela metade.
# =============================================================================
set -euo pipefail

EXPORT="${1:?uso: importar.sh <pasta-da-exportacao> <url-do-banco-novo>}"
DB="${2:?uso: importar.sh <pasta-da-exportacao> <url-do-banco-novo>}"
AQUI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RAIZ="$(cd "$AQUI/../.." && pwd)"
MIGRATIONS="${MIGRATIONS:-$RAIZ/supabase/migrations}"

ok()  { printf '\033[32m✓\033[0m %s\n' "$*"; }
erro(){ printf '\033[31m✗\033[0m %s\n' "$*"; exit 1; }
sql() { psql "$DB" -X -q -v ON_ERROR_STOP=1 "$@"; }

for f in 02-dados-public.sql 03-usuarios-login.csv; do [ -f "$EXPORT/banco/$f" ] || erro "Falta $EXPORT/banco/$f"; done
sql -Atc 'select 1' >/dev/null || erro "Não conectou em $DB"
[ "$(sql -Atc "select count(*) from pg_tables where schemaname = 'public'")" = 0 ] \
  || erro "O banco de destino já tem tabelas em public. Use um banco novo e vazio (createdb ...)."
[ "$(sql -Atc 'select rolsuper from pg_roles where rolname = current_user')" = t ] \
  || erro "Conecte com um superusuário (a carga desliga os triggers com session_replication_role)."

sql -1 -f "$AQUI/00-plataforma.sql"
ok "Base da plataforma (papéis, auth, storage)"

# cada migration num comando próprio (valor novo de enum só vale depois do commit)
for m in $(ls "$MIGRATIONS"/*.sql | sort); do sql -1 -f "$m"; done
ok "Estrutura: $(ls "$MIGRATIONS"/*.sql | wc -l) migrations aplicadas"

# dados: as migrations já inseriram o catálogo padrão; esvazia e carrega o de produção
TABELAS="$(sql -Atc "select string_agg(format('public.%I', tablename), ', ') from pg_tables where schemaname = 'public'")"
{
  echo "set session_replication_role = replica;"
  echo "truncate $TABELAS cascade;"
  # o dump do Supabase traz comandos do servidor de lá que não existem aqui
  grep -v -E '^(SET transaction_timeout|\\restrict|\\unrestrict)' "$EXPORT/banco/02-dados-public.sql"
} | sql -1 -f - >/dev/null
ok "Dados do sistema carregados"

sql -1 <<EOF
set session_replication_role = replica;
create temp table u (like auth.users);
\copy u (id, email, encrypted_password, email_confirmed_at, last_sign_in_at, banned_until, raw_app_meta_data, raw_user_meta_data, created_at, updated_at, deleted_at) from '$EXPORT/banco/03-usuarios-login.csv' csv header
insert into auth.users select * from u;
EOF
ok "Usuários de login: $(sql -Atc 'select count(*) from auth.users')"

if [ -f "$EXPORT/banco/04-buckets.csv" ] && [ -f "$EXPORT/banco/05-arquivos-storage.csv" ]; then
  sql -1 <<EOF
create temp table b (like storage.buckets);
\copy b (id, name, public, file_size_limit, allowed_mime_types, created_at, updated_at) from '$EXPORT/banco/04-buckets.csv' csv header
insert into storage.buckets select * from b on conflict (id) do nothing;
create temp table o (like storage.objects);
\copy o (id, bucket_id, name, owner, owner_id, metadata, created_at, updated_at) from '$EXPORT/banco/05-arquivos-storage.csv' csv header
insert into storage.objects select * from o on conflict do nothing;
EOF
  ok "Índice dos arquivos: $(sql -Atc 'select count(*) from storage.objects') registro(s)"
fi

# perfis sem usuário de login (não deveria haver): avisa, não apaga
ORFAOS="$(sql -Atc 'select count(*) from public.profiles p where not exists (select 1 from auth.users u where u.id = p.id)')"
[ "$ORFAOS" = 0 ] || printf '\033[33m!\033[0m %s perfil(is) sem usuário de login correspondente\n' "$ORFAOS"

if [ -f "$EXPORT/banco/contagens.txt" ]; then
  sql -At -F ';' -f "$RAIZ/migracao/contagens.sql" > /tmp/frotas-contagens-destino.txt
  if diff <(sort "$EXPORT/banco/contagens.txt") <(sort /tmp/frotas-contagens-destino.txt) >/tmp/frotas-contagens-diff.txt; then
    ok "Conferência: todas as tabelas com o mesmo número de linhas da exportação"
  else
    printf '\033[33m!\033[0m Contagens diferentes (< exportação, > importado):\n'; cat /tmp/frotas-contagens-diff.txt
    exit 1
  fi
fi
ok "Importação concluída"
