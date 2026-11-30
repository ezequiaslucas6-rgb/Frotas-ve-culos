#!/usr/bin/env bash
# =============================================================================
# Cria a estrutura do sistema num banco PostgreSQL NOVO e vazio, SEM dados (instalação nova).
# Para trazer os dados do sistema antigo use importar.sh (ele já faz esta parte).
#
#   bash migracao/postgres-local/instalar-banco.sh postgresql://postgres:SENHA@localhost:5432/frotas
# =============================================================================
set -euo pipefail
DB="${1:?uso: instalar-banco.sh <url-do-banco>}"
AQUI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RAIZ="$(cd "$AQUI/../.." && pwd)"
sql() { psql "$DB" -X -q -v ON_ERROR_STOP=1 "$@"; }
[ "$(sql -Atc "select count(*) from pg_tables where schemaname = 'public'")" = 0 ] || { echo "O banco já tem tabelas em public."; exit 1; }
sql -1 -f "$AQUI/00-plataforma.sql"
for m in $(ls "$RAIZ"/supabase/migrations/*.sql | sort); do sql -1 -f "$m"; done
echo "✓ Estrutura criada ($(ls "$RAIZ"/supabase/migrations/*.sql | wc -l) migrations). Crie o primeiro admin com criar-admin.sql."
