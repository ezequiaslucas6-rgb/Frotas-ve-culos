#!/usr/bin/env bash
# =============================================================================
# Exporta TUDO do Rodar — Gestão de Frotas para a migração ao servidor da empresa:
#
#   banco/      estrutura + dados do banco (Postgres), usuários de login, índice dos arquivos
#   arquivos/   todas as fotos e documentos do Storage (checklists, veículos, CNH, cupons, perfis)
#   codigo/     o código-fonte na versão que está rodando
#   segredos/   o .env de produção e a chave de assinatura do APK (se existirem)
#
# Rode NA VPS (precisa de Docker), na pasta do sistema:
#   cd /opt/frotas && bash migracao/exportar.sh
#
# Vai pedir a "connection string" do banco do Supabase:
#   Supabase → botão "Connect" (topo) → "Session pooler" → copie a URI e troque [YOUR-PASSWORD]
#   pela senha do banco (Project Settings → Database → Reset database password, se não lembrar).
#   Ex.: postgresql://postgres.abcdefgh:SENHA@aws-0-sa-east-1.pooler.supabase.com:5432/postgres
# (ou passe em SUPABASE_DB_URL=... bash migracao/exportar.sh)
#
# O resultado tem DADOS PESSOAIS, hashes de senha e chaves: entregue por meio seguro
# (pendrive/HD criptografado ou transferência direta ao servidor), NUNCA pelo GitHub/WhatsApp/e-mail.
# =============================================================================
set -uo pipefail

PASTA_SISTEMA="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${ENV_FILE:-$PASTA_SISTEMA/.env}"
SAIDA="${SAIDA:-$HOME/frotas-exportacao-$(date +%Y%m%d-%H%M)}"
IMG_PG="${IMG_PG:-postgres:17-alpine}"
IMG_NODE="${IMG_NODE:-node:22-alpine}"

ok()   { printf '\033[32m✓\033[0m %s\n' "$*"; }
aviso(){ printf '\033[33m!\033[0m %s\n' "$*"; AVISOS=$((AVISOS + 1)); }
erro() { printf '\033[31m✗\033[0m %s\n' "$*"; exit 1; }
AVISOS=0

command -v docker >/dev/null || erro "Docker não encontrado."
[ -f "$ENV_FILE" ] || erro "Não achei o $ENV_FILE (rode na pasta do sistema, ex.: /opt/frotas)."

ler_env() { grep -E "^$1=" "$ENV_FILE" | tail -1 | cut -d= -f2- | sed -e 's/^"//' -e 's/"$//' -e "s/^'//" -e "s/'$//"; }
SUPABASE_URL="$(ler_env NEXT_PUBLIC_SUPABASE_URL)"
SERVICE_KEY="$(ler_env SUPABASE_SERVICE_ROLE_KEY)"

if [ -z "${SUPABASE_DB_URL:-}" ]; then
  echo "Cole a connection string do banco (Supabase → Connect → Session pooler), com a senha:"
  read -rs SUPABASE_DB_URL; echo
fi
[[ "$SUPABASE_DB_URL" == postgres* ]] || erro "Connection string inválida (deve começar com postgresql://)."

mkdir -p "$SAIDA"/{banco,arquivos,codigo,segredos} || erro "Não consegui criar $SAIDA"
chmod 700 "$SAIDA"
echo "Exportando para $SAIDA"

# pg_dump/psql em container (não precisa instalar nada na VPS); --network host para alcançar o Supabase
pg() { docker run --rm -i --network host -e PGCONNECT_TIMEOUT=20 -v "$SAIDA/banco:/out" "$IMG_PG" "$@"; }

pg psql "$SUPABASE_DB_URL" -Atc 'select 1' >/dev/null 2>&1 || erro "Não conectou no banco. Confira a connection string/senha (use a do Session pooler, porta 5432)."
ok "Conectado ao banco"
pg psql "$SUPABASE_DB_URL" -Atc 'select version()' > "$SAIDA/banco/versao-postgres.txt" 2>/dev/null

# ---------------------------------------------------------------- banco
# Só as tabelas do Frotas: o mesmo projeto Supabase pode guardar tabelas de OUTROS sistemas
# (ex.: escala_*), que não entram na exportação.
TABELAS_FROTAS=(abastecimentos checklist_fotos checklist_itens checklist_modelo checklist_rascunhos checklists filiais
  liberacoes_diarias manutencoes motoristas profiles push_disparos push_dispositivos veiculo_bloqueios veiculos)
SO_FROTAS=(); for t in "${TABELAS_FROTAS[@]}"; do SO_FROTAS+=(-t "public.$t"); done
LISTA_SQL="$(printf "'%s'," "${TABELAS_FROTAS[@]}")"; LISTA_SQL="${LISTA_SQL%,}"
OUTRAS=(); while read -r t; do [ -n "$t" ] && OUTRAS+=(-T "public.$t"); done < <(pg psql "$SUPABASE_DB_URL" -Atc \
  "select tablename from pg_tables where schemaname = 'public' and tablename not in ($LISTA_SQL) order by 1" 2>/dev/null)
[ "${#OUTRAS[@]}" -gt 0 ] && echo "  (ficam de fora $(( ${#OUTRAS[@]} / 2 )) tabela(s) de outros sistemas no mesmo projeto)"

# 1) estrutura (tabelas, view, funções, triggers, RLS) do Frotas, para consulta/comparação
pg pg_dump "$SUPABASE_DB_URL" --schema-only --schema=public --schema=private "${OUTRAS[@]}" --no-owner --no-privileges -f /out/01-estrutura-public.sql \
  && ok "Estrutura do banco (01-estrutura-public.sql)" || aviso "Falhou a estrutura do banco"

# 2) dados das tabelas do Frotas
pg pg_dump "$SUPABASE_DB_URL" --data-only "${SO_FROTAS[@]}" --no-owner --no-privileges -f /out/02-dados-public.sql \
  && ok "Dados do sistema (02-dados-public.sql)" || aviso "Falhou a exportação dos dados"

# 3) usuários de login (senha em hash bcrypt: continua valendo em qualquer sistema com bcrypt)
pg psql "$SUPABASE_DB_URL" -v ON_ERROR_STOP=1 -c "\copy (
  select id, email, encrypted_password, email_confirmed_at, last_sign_in_at, banned_until,
         raw_app_meta_data, raw_user_meta_data, created_at, updated_at, deleted_at
    from auth.users where id in (select id from public.profiles) order by created_at
) to '/out/03-usuarios-login.csv' csv header" >/dev/null \
  && ok "Usuários de login (03-usuarios-login.csv)" || aviso "Falhou a exportação dos usuários de login"

# 4) índice dos arquivos e buckets (metadados do Storage)
pg psql "$SUPABASE_DB_URL" -v ON_ERROR_STOP=1 -c "\copy (
  select id, name, public, file_size_limit, allowed_mime_types, created_at, updated_at from storage.buckets
   where id in ('checklists', 'veiculos', 'motoristas', 'abastecimentos', 'perfis') order by id
) to '/out/04-buckets.csv' csv header" >/dev/null \
  && pg psql "$SUPABASE_DB_URL" -v ON_ERROR_STOP=1 -c "\copy (
  select id, bucket_id, name, owner, owner_id, metadata, created_at, updated_at from storage.objects
   where bucket_id in ('checklists', 'veiculos', 'motoristas', 'abastecimentos', 'perfis') order by bucket_id, name
) to '/out/05-arquivos-storage.csv' csv header" >/dev/null \
  && ok "Índice dos arquivos (04-buckets.csv, 05-arquivos-storage.csv)" || aviso "Falhou o índice dos arquivos"

# 5) logins no formato do Supabase (auth.users + auth.identities), para o Caminho A (Supabase
#    instalado no servidor). Pode trazer logins de outros sistemas do mesmo projeto: o guia
#    mostra como apagá-los depois de restaurar (os que não têm perfil no Frotas).
rm -f "$SAIDA/banco/06-banco-completo.dump"
pg pg_dump "$SUPABASE_DB_URL" -Fc --data-only -t auth.users -t auth.identities --no-owner --no-privileges \
  -f /out/06-logins-supabase.dump \
  && ok "Logins no formato do Supabase (06-logins-supabase.dump)" || aviso "Falhou o 06-logins-supabase.dump (só faz falta no Caminho A)"

# 6) contagem de linhas por tabela, para conferir depois da importação
pg psql "$SUPABASE_DB_URL" -At -F ';' -f - > "$SAIDA/banco/contagens.txt" 2>/dev/null < "$PASTA_SISTEMA/migracao/contagens.sql" \
  && ok "Contagens (contagens.txt)" || aviso "Falhou a contagem de linhas"

# ---------------------------------------------------------------- arquivos
if [ -n "$SUPABASE_URL" ] && [ -n "$SERVICE_KEY" ]; then
  echo "Baixando os arquivos do Storage (pode demorar; se cair, rode de novo com SAIDA=$SAIDA que continua de onde parou)…"
  docker run --rm --network host -e SUPABASE_URL="$SUPABASE_URL" -e SUPABASE_SERVICE_ROLE_KEY="$SERVICE_KEY" \
    -v "$PASTA_SISTEMA/migracao:/script:ro" -v "$SAIDA/arquivos:/out" "$IMG_NODE" node /script/baixar-arquivos.mjs /out \
    && ok "Arquivos baixados (arquivos/)" || aviso "Alguns arquivos falharam: veja arquivos/falhas.txt e rode de novo com SAIDA=$SAIDA"
else
  aviso "NEXT_PUBLIC_SUPABASE_URL ou SUPABASE_SERVICE_ROLE_KEY ausente no .env: arquivos NÃO baixados"
fi

# ---------------------------------------------------------------- código
if git -C "$PASTA_SISTEMA" rev-parse --git-dir >/dev/null 2>&1; then
  REV="$(git -C "$PASTA_SISTEMA" rev-parse --short HEAD)"
  git -C "$PASTA_SISTEMA" archive --format=tar.gz -o "$SAIDA/codigo/frotas-codigo-$REV.tar.gz" HEAD \
    && { git -C "$PASTA_SISTEMA" log -1 --format='commit %H%nbranch %D%ndata %ci%n%s' > "$SAIDA/codigo/versao.txt"; ok "Código-fonte (codigo/frotas-codigo-$REV.tar.gz)"; } \
    || aviso "Falhou o pacote do código"
  [ -n "$(git -C "$PASTA_SISTEMA" status --porcelain --untracked-files=no)" ] && aviso "Há alterações locais não commitadas na VPS (não entram no pacote do código)"
else
  tar --exclude=node_modules --exclude=.next --exclude=.env -czf "$SAIDA/codigo/frotas-codigo.tar.gz" -C "$PASTA_SISTEMA" . \
    && ok "Código-fonte (codigo/frotas-codigo.tar.gz)" || aviso "Falhou o pacote do código"
fi

# ---------------------------------------------------------------- segredos
cp "$ENV_FILE" "$SAIDA/segredos/env-producao.txt" && ok "Variáveis de produção (segredos/env-producao.txt)"
for k in "$HOME/rodar-chave-apk" /root/rodar-chave-apk; do
  if [ -e "$k" ]; then cp -r "$k" "$SAIDA/segredos/" && ok "Chave de assinatura do APK (segredos/$(basename "$k"))"; break; fi
done
crontab -l > "$SAIDA/segredos/crontab-vps.txt" 2>/dev/null || true
for c in /etc/caddy/sites/frotas*.caddy; do [ -f "$c" ] && cp "$c" "$SAIDA/segredos/"; done
chmod -R go-rwx "$SAIDA"

# ---------------------------------------------------------------- conferência
( cd "$SAIDA" && find banco codigo segredos -type f -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS ) 2>/dev/null
cat > "$SAIDA/LEIA-ME.txt" <<EOF
Exportação do Rodar — Gestão de Frotas, gerada em $(date '+%d/%m/%Y %H:%M') na VPS.
Guia completo da migração: migracao/MIGRACAO.md dentro do código (codigo/*.tar.gz).

banco/01-estrutura-public.sql   estrutura (pg_dump --schema-only do schema public)
banco/02-dados-public.sql       dados de todas as tabelas do sistema
banco/03-usuarios-login.csv     usuários de login (senha em hash bcrypt)
banco/04-buckets.csv            pastas de arquivos
banco/05-arquivos-storage.csv   índice dos arquivos (bucket, caminho, tamanho...)
banco/06-logins-supabase.dump   logins no formato do Supabase (pg_restore), para Supabase no servidor
banco/contagens.txt             linhas por tabela (para conferir a importação)
arquivos/<bucket>/<caminho>     as fotos e documentos (mesmo caminho gravado no banco)
codigo/                         código-fonte da versão em produção
segredos/                       .env de produção, chave do APK, crontab, site do Caddy

CONTÉM DADOS PESSOAIS E SEGREDOS. Guarde criptografado e apague as cópias temporárias.
Conferir integridade: sha256sum -c SHA256SUMS
EOF

du -sh "$SAIDA" 2>/dev/null | awk '{print "Tamanho total: " $1}'
if [ "$AVISOS" -gt 0 ]; then
  aviso "Terminou com $AVISOS aviso(s) acima. Corrija e rode de novo com SAIDA=$SAIDA."
else
  ok "Exportação completa em $SAIDA"
fi
echo "Para levar num arquivo só:  tar -czf frotas-exportacao.tar.gz -C \"$(dirname "$SAIDA")\" \"$(basename "$SAIDA")\""
