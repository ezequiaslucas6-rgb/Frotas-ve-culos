#!/usr/bin/env bash
# =============================================================================
# Roda os scripts de banco (importar.sh / instalar-banco.sh) dentro de um container com psql,
# para quem não tem o PostgreSQL instalado na máquina. O banco precisa estar acessível em
# 127.0.0.1 (ex.: o do docker-compose.servidor.yml, porta 5432).
#
#   bash migracao/postgres-local/no-docker.sh importar.sh /caminho/frotas-exportacao postgresql://postgres:SENHA@127.0.0.1:5432/frotas
#   bash migracao/postgres-local/no-docker.sh instalar-banco.sh postgresql://postgres:SENHA@127.0.0.1:5432/frotas
#   bash migracao/postgres-local/no-docker.sh psql postgresql://... -v email="'a@b.com'" ... -f /repo/migracao/postgres-local/criar-admin.sql
# =============================================================================
set -euo pipefail
RAIZ="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CMD="${1:?uso: no-docker.sh importar.sh|instalar-banco.sh|psql ...}"; shift
MONTAR=(-v "$RAIZ:/repo:ro")
ARGS=()
for a in "$@"; do
  if [ -d "$a" ]; then MONTAR+=(-v "$(cd "$a" && pwd):/exportacao:ro"); ARGS+=(/exportacao); else ARGS+=("$a"); fi
done
case "$CMD" in
  psql) exec docker run --rm -i --network host "${MONTAR[@]}" postgres:16 psql "${ARGS[@]}" ;;
  *)    exec docker run --rm -i --network host "${MONTAR[@]}" postgres:16 bash "/repo/migracao/postgres-local/$CMD" "${ARGS[@]}" ;;
esac
