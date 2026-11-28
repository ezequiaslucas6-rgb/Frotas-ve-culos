# Migração do Rodar — Gestão de Frotas para o servidor da empresa

Guia para o novo responsável técnico. Cobre **o que existe hoje**, **o que exportar**, **como montar no servidor
da empresa** (banco local, sem o Supabase na nuvem) e **como conferir** que nada se perdeu.

Tudo o que está aqui foi testado: a exportação e a importação foram executadas num PostgreSQL 16 limpo, e o banco
importado ficou **idêntico** ao de origem (estrutura e dados), com as regras de acesso funcionando.

| Arquivo | Para quê |
|---|---|
| `migracao/exportar.sh` | Roda na VPS atual: exporta banco, logins, arquivos (fotos/CNH/cupons), código e segredos |
| `migracao/baixar-arquivos.mjs` | Usado pelo exportar.sh: baixa todos os arquivos do Storage (retoma se cair) |
| `migracao/postgres-local/00-plataforma.sql` | O mínimo do Supabase (papéis, `auth.users`, `auth.uid()`, `storage.*`) para um Postgres puro |
| `migracao/postgres-local/importar.sh` | Monta o banco no Postgres da empresa e carrega os dados exportados, com conferência |
| `migracao/postgres-local/schema-completo.sql` | Estrutura completa do banco num arquivo só (para leitura/análise) |
| `migracao/DICIONARIO-DE-DADOS.md` | Tabelas, colunas, tipos, chaves, regras de acesso, funções e buckets |
| `migracao/enviar-arquivos.mjs` | Caminho A: envia os arquivos para um Supabase instalado no servidor |
| `migracao/contagens.sql` | Linhas por tabela (usado na conferência da exportação × importação) |
| `supabase/migrations/*.sql` | O histórico da estrutura do banco: 15 arquivos, aplicados em ordem |

---

## 1. Como o sistema é hoje

```
Celular (APK Android = WebView)  ┐
Navegador (PC / celular, PWA)    ┴─ HTTPS ─> Caddy (VPS) ─> container Docker "frotas" (Next.js 16, porta 3010)
                                                                │
                                ┌───────────────────────────────┼──────────────────────────────┐
                         Supabase (nuvem)                 Google Gemini                Web Push / Firebase FCM
                 Postgres + Auth + Storage + API       (leitura do cupom, opcional)    (notificações 08:00 / 08:30)
crontab da VPS ─> /api/cron/alertas (diário) e /api/cron/lembretes (todo minuto)
```

- **Aplicação:** Next.js 16 (App Router, Server Actions), React 19, TypeScript, Tailwind 4. Build e execução em
  Docker (`Dockerfile`, `docker-compose.yml`). Instalação/atualização: `deploy/instalar-vps.sh`, `deploy/atualizar.sh`.
- **APK:** `android/` (Kotlin, WebView que abre o endereço do sistema). Gerado e publicado pelo GitHub Actions
  (`.github/workflows/android.yml`), com atualização automática dentro do app.
- **Código-fonte:** repositório GitHub `ezequiaslucas6-rgb/Frotas-ve-culos`, branch **`claude/wizardly-shannon-bilya7`**
  (a versão completa e atual; o `exportar.sh` também empacota a versão que está rodando na VPS).

### O que o sistema usa do Supabase

Esta é a parte que importa para sair do Supabase. São **quatro serviços**:

| Serviço | Como é usado | Onde no código |
|---|---|---|
| **Banco PostgreSQL** | Todas as tabelas. Boa parte das regras de negócio está **no banco**: funções (`salvar_checklist`, `decidir_liberacao_diaria`, `liberar_veiculo`…), triggers (KM, bloqueio por avaria) e **64 políticas de RLS** (cada filial só vê o que é dela; o motorista só vê o próprio veículo) | `supabase/migrations` |
| **Auth (login)** | E-mail e senha; sessão em cookie (JWT) renovada a cada uso; o Admin cria supervisores/motoristas pela API de administração | `src/lib/supabase/*`, `src/proxy.ts`, `src/lib/auth.ts`, `src/actions/supervisores.ts`, `src/actions/motoristas.ts` |
| **API de dados (PostgREST)** | O app não abre conexão direta com o banco: lê e grava via `supabase-js` (`.from('tabela')…`, `.rpc(...)`) **com o login do usuário**, e é por isso que a RLS do banco protege cada consulta | ~45 arquivos em `src/app`, `src/actions`, `src/lib` |
| **Storage (arquivos)** | 5 buckets privados: `checklists`, `veiculos`, `motoristas` (CNH), `abastecimentos` (cupons), `perfis`. O navegador envia direto (upload assinado) e as telas mostram por URL assinada | `src/lib/storage.ts`, `src/components/ui/file-upload.tsx`, `src/components/checklist/checklist-wizard.tsx`, `src/actions/cupom.ts`, `src/actions/checklists.ts` |

Não usa: Realtime, Edge Functions, extensões especiais (só `gen_random_uuid()`, nativo do Postgres 13+).

---

> **Atualização: o sistema já roda direto no PostgreSQL da empresa, sem Supabase.** O "Caminho B" abaixo está pronto
> no código: siga **[`SERVIDOR-LOCAL.md`](SERVIDOR-LOCAL.md)** (Docker + PostgreSQL + importação + APK). As seções
> abaixo ficam como referência.

## 2. Dois caminhos para o servidor da empresa

### Caminho A — Supabase instalado no próprio servidor (recomendado para migrar com segurança)

O Supabase é **software livre** e roda em Docker no servidor da empresa: o banco é um **PostgreSQL local**, sob
controle da empresa, sem nuvem nem mensalidade. O código do sistema **não muda nada**: troca-se só o endereço e as
chaves no `.env`. É o caminho com menor risco e dá para fazer em um dia.

1. Instalar no servidor: <https://supabase.com/docs/guides/self-hosting/docker> (gera `JWT_SECRET`, `ANON_KEY`,
   `SERVICE_ROLE_KEY` e a senha do Postgres; publique a porta 8000 por trás do HTTPS da empresa).
2. Estrutura: aplicar `supabase/migrations/*.sql` em ordem no banco novo (`psql -v ON_ERROR_STOP=1 -1 -f <arquivo>`,
   um por vez).
3. Dados do sistema: esvaziar as tabelas de `public` (as migrations inserem o catálogo padrão de fotos) e carregar
   `banco/02-dados-public.sql` com `set session_replication_role = replica;` antes (o `importar.sh` mostra exatamente
   esses comandos).
4. Logins (mantém as senhas): `pg_restore -d "$BANCO_NOVO" --data-only banco/06-logins-supabase.dump` e, em seguida,
   apague os logins de outros sistemas que dividiam o projeto: `delete from auth.users where id not in (select id from public.profiles);`
5. Arquivos: `SUPABASE_URL=<novo> SUPABASE_SERVICE_ROLE_KEY=<nova> node migracao/enviar-arquivos.mjs <exportação>/arquivos`
6. No `.env` do app: `NEXT_PUBLIC_SUPABASE_URL`, `NEXT_PUBLIC_SUPABASE_ANON_KEY` e `SUPABASE_SERVICE_ROLE_KEY` do
   Supabase novo; depois `docker compose up -d --build` (o endereço entra no build).
7. Conferir (seção 5).

### Caminho B — PostgreSQL puro, sem nenhum componente do Supabase

O **banco** fica pronto com o `importar.sh` (testado): mesma estrutura, mesmos dados, mesmas regras de acesso,
logins com a senha preservada (hash bcrypt em `auth.users.encrypted_password`) e o índice dos arquivos.

```bash
createdb frotas
bash migracao/postgres-local/importar.sh <pasta-da-exportação> postgresql://postgres:SENHA@localhost:5432/frotas
# arquivos: copie <pasta-da-exportação>/arquivos/ para o disco/servidor de arquivos da empresa
```

O que **precisa ser reescrito no app** (o banco não muda), porque hoje ele fala com o Supabase pela API:

| Hoje (Supabase) | Substituto no Caminho B | Observação |
|---|---|---|
| `supabase-js` `.from()/.rpc()` via PostgREST | Driver `pg` (node-postgres) ou um query builder (Kysely/Drizzle) | **Para manter toda a segurança do banco**, rode cada requisição numa transação com `set local role authenticated;` e `select set_config('request.jwt.claim.sub', '<id do usuário>', true);`: assim `auth.uid()` e as 64 políticas de RLS continuam valendo sem mudar uma linha de SQL (é exatamente o que os testes em `supabase/tests` fazem). Para tarefas de sistema (cron), use um papel com `bypassrls` (como o `service_role`) |
| Supabase Auth (login, cookie, criar usuário) | Login próprio: bcrypt contra `auth.users.encrypted_password` + sessão em cookie assinado (ex.: Auth.js, iron-session) | Sessão longa (o motorista fica logado no celular para receber as notificações). `src/proxy.ts` e `src/lib/auth.ts` concentram a checagem |
| Supabase Storage (buckets privados, URL assinada) | Pasta no disco ou MinIO/S3 da empresa, no **mesmo caminho** `<bucket>/<caminho>` que está gravado no banco | Upload por rota própria do app; leitura por rota autenticada que confere a permissão (as regras estão nas políticas de `storage.objects` no `schema-completo.sql`) |
| `auth.admin.*` (criar/excluir login de supervisor e motorista) | `insert`/`update` em `auth.users` com hash bcrypt | `src/actions/supervisores.ts`, `src/actions/motoristas.ts` |

Estimativa: é uma troca da camada de acesso (cerca de 65 arquivos citam o cliente do Supabase, a maioria com
consultas simples de trocar). As regras de negócio (no banco e em `src/lib`) e as telas ficam como estão. Os testes
(`npm test` e `supabase/tests`) ajudam a validar a troca.

> Opção intermediária: Postgres puro + **PostgREST** (o mesmo servidor de API que o Supabase usa, open source) +
> login próprio. Mantém quase todas as consultas do app; muda só o login e os arquivos.

---

## 3. Exportar (na VPS atual)

Escolha um horário sem uso (ex.: à noite). O que for lançado depois da exportação não entra.

```bash
cd /opt/frotas
git pull                      # traz a pasta migracao/
bash migracao/exportar.sh     # pede a connection string do banco (Supabase → Connect → Session pooler)
```

Só entram as tabelas, logins e arquivos do Frotas: se o projeto Supabase também guarda outros sistemas (ex.: tabelas
`escala_*`), eles ficam de fora.

Resultado em `~/frotas-exportacao-AAAAMMDD-HHMM/`:

| Pasta/arquivo | Conteúdo |
|---|---|
| `banco/01-estrutura-public.sql` | Estrutura do banco de produção (`pg_dump --schema-only`), para comparar com o `schema-completo.sql` |
| `banco/02-dados-public.sql` | Dados de todas as tabelas do sistema |
| `banco/03-usuarios-login.csv` | Logins (e-mail, hash bcrypt da senha, datas) |
| `banco/04-buckets.csv`, `banco/05-arquivos-storage.csv` | Buckets e índice de todos os arquivos |
| `banco/06-logins-supabase.dump` | Logins no formato do Supabase (`auth.users` + `auth.identities`), para o Caminho A |
| `banco/contagens.txt` | Linhas por tabela, para a conferência |
| `arquivos/<bucket>/<caminho>` | Todas as fotos e documentos + `indice-arquivos.csv` |
| `codigo/` | Código-fonte da versão em produção (`git archive`) e o commit |
| `segredos/` | `.env` de produção, chave de assinatura do APK, crontab e o site do Caddy |
| `SHA256SUMS`, `LEIA-ME.txt` | Integridade (`sha256sum -c SHA256SUMS`) e resumo |

Se cair no meio (internet, arquivos grandes), rode de novo com `SAIDA=<mesma pasta> bash migracao/exportar.sh`:
os arquivos já baixados são pulados.

---

## 4. Segredos e integrações que precisam ir junto

| Item | Onde está | Por que importa |
|---|---|---|
| `.env` de produção | `segredos/env-producao.txt` | Todas as chaves abaixo. Variáveis explicadas em `.env.example` |
| `VAPID_PUBLIC_KEY` / `VAPID_PRIVATE_KEY` / `VAPID_SUBJECT` | `.env` | Notificações no navegador. **Mantenha as mesmas**: com chaves novas, cada pessoa precisa reativar as notificações |
| `FCM_CONTA_SERVICO_BASE64` | `.env` | Notificações no APK (Firebase). O projeto Firebase continua o mesmo |
| `GEMINI_API_KEY`, `GEMINI_MODELOS` | `.env` | Leitura do cupom (opcional; sem ela o lançamento é digitado) |
| `CRON_SECRET` + crontab | `.env`, `segredos/crontab-vps.txt`, `deploy/crontab.txt` | Sem os dois crons não há alertas de revisão nem lembretes das 08:00/08:30 |
| `MOTORISTA_DADOS_OBRIGATORIOS` | `.env` | Hoje desligado (fase de testes); `1` volta a exigir CPF/WhatsApp/CNH |
| Chave de assinatura do APK | `segredos/rodar-chave-apk/` e secrets do GitHub (`ANDROID_KEYSTORE_*`, `ANDROID_KEY_*`, `GOOGLE_SERVICES_JSON_BASE64`) | **Sem a mesma chave, o APK novo não instala por cima do atual**: cada celular teria de desinstalar e instalar de novo |
| Endereço do sistema no APK | `android/app/build.gradle.kts` (`appUrl`) e o workflow `android.yml` (`app_url`) | O APK abre um endereço fixo. Se o domínio mudar, gere um APK novo com o endereço novo (e, se possível, deixe o endereço antigo redirecionando por um tempo) |
| HTTPS / domínio | `segredos/frotas*.caddy` | Hoje o Caddy publica o container (porta 3010). No servidor da empresa, qualquer proxy com HTTPS serve; **câmera e notificações exigem HTTPS** |

Fuso de negócio: `America/Porto_Velho` (Pimenta Bueno/RO), definido no código; não depende do fuso do servidor.

---

## 5. Conferência depois da importação

- [ ] `importar.sh` terminou com **"Conferência: todas as tabelas com o mesmo número de linhas da exportação"**
- [ ] `arquivos/indice-arquivos.csv` tem o mesmo número de linhas que `banco/05-arquivos-storage.csv` (menos o cabeçalho)
- [ ] Login com um Admin, um supervisor e um motorista (mesmas senhas de antes)
- [ ] Supervisor de uma filial **não** vê veículos de outra; motorista vê só o próprio veículo
- [ ] Abrir um checklist antigo com fotos; um abastecimento com cupom; a CNH de um motorista
- [ ] Fazer um checklist diário novo no celular (câmera, envio, KM atualizado)
- [ ] Notificação de teste (Perfil → *Enviar teste*) no PC e no APK
- [ ] Os dois crons respondendo (`curl -H "Authorization: Bearer $CRON_SECRET" https://<endereço>/api/cron/alertas`)

## 6. Virada e segurança

1. Avise os usuários do horário; exporte; importe; confira (seção 5).
2. Aponte o domínio para o servidor da empresa (ou gere o APK com o endereço novo).
3. Mantenha o projeto Supabase antigo **parado, sem apagar**, por algumas semanas, como garantia.
4. Depois de tudo validado: **troque as chaves que viajaram no pacote** (senha do banco antigo, `SUPABASE_SERVICE_ROLE_KEY`,
   `GEMINI_API_KEY`, `CRON_SECRET`) e apague as cópias temporárias da exportação.
5. O pacote tem **dados pessoais** (LGPD) e hashes de senha: guarde criptografado e entregue por meio seguro, nunca
   pelo GitHub (o repositório é público), WhatsApp ou e-mail.

## 7. Rodar os testes (para quem for mexer no código)

```bash
npm ci && npm test && npx tsc --noEmit && npm run build    # app
cd supabase/tests && npm ci && npx vitest run              # banco: RLS e regras, num Postgres embutido (PGlite)
```
