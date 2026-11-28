# Instalar no servidor da empresa (PostgreSQL próprio, sem Supabase)

O sistema roda **direto num PostgreSQL** (o da empresa ou um que sobe junto, em Docker), com **login próprio** e as
**fotos numa pasta do servidor**. Não há nenhum serviço do Supabase envolvido.

O que muda por dentro, sem mudar as telas:

| Antes (Supabase) | Agora (modo local) |
|---|---|
| Banco na nuvem do Supabase | **PostgreSQL da empresa** (15 ou mais novo). Mesma estrutura, mesmas regras de acesso (cada filial só vê o que é dela; o motorista só o próprio veículo) |
| Login do Supabase | **Login próprio**: e-mail e senha conferidos no banco (as senhas antigas continuam valendo), sessão em cookie assinado, válida por 400 dias e renovada com o uso |
| Storage do Supabase | **Pasta no servidor** (`ARQUIVOS_DIR`), no mesmo caminho gravado no banco: `<pasta>/<bucket>/<caminho>`. Os links das fotos são assinados e expiram |

O modo é escolhido sozinho: com `DATABASE_URL` no `.env`, o sistema usa o PostgreSQL; sem ela, o Supabase (como antes).

Tudo foi testado com o app de produção e um PostgreSQL 16, conectando com o usuário restrito `frotas_app`:
- todas as telas dos três papéis (admin, supervisor e motorista);
- o checklist completo pelo celular, com as 17 fotos pela câmera;
- abastecimento com foto do cupom, cadastro de veículo e manutenção;
- criar supervisor, liberar e remover acesso de motorista, trocar senha e sair;
- decisão diária do supervisor, modelos de checklist e os crons;
- as regras de acesso por filial, inclusive nos arquivos.

---

## Requisitos

- Servidor Linux com **Docker** (e `docker compose`).
- **HTTPS** na frente do sistema (Caddy, Nginx, IIS…): a câmera do celular e as notificações só funcionam com HTTPS.
- O pacote da exportação (`frotas-exportacao`), se for trazer os dados do sistema antigo.

## 1. Código e configuração

```bash
git clone https://github.com/ezequiaslucas6-rgb/Frotas-ve-culos.git /opt/frotas
cd /opt/frotas && git checkout claude/wizardly-shannon-bilya7
cp .env.servidor.example .env
```

Preencha o `.env` (cada linha está explicada no arquivo):
- `BANCO_SENHA`: senha do usuário `postgres` do banco (se for usar o PostgreSQL do Docker).
- `AUTH_SECRET` e `CRON_SECRET`: gere cada um com `openssl rand -hex 32`.
- `VAPID_*`, `FCM_CONTA_SERVICO_BASE64`, `GEMINI_*`: copie de `segredos/env-producao.txt` da exportação. Mantenha as
  mesmas chaves VAPID, senão cada pessoa precisa reativar as notificações.
- `DATABASE_URL`: preencha no passo 3.

## 2. Banco de dados

**Opção A — PostgreSQL junto, em Docker** (mais simples):
```bash
docker compose -f docker-compose.servidor.yml --profile banco up -d banco
```
Ele fica em `127.0.0.1:5432`, só acessível pelo próprio servidor. Os dados ficam no volume `frotas-banco`.

**Opção B — PostgreSQL que a empresa já tem:** crie um banco vazio (`createdb frotas`) e use o endereço dele nos
comandos abaixo.

### Trazer os dados do sistema antigo
```bash
# com psql instalado na máquina:
bash migracao/postgres-local/importar.sh /caminho/frotas-exportacao postgresql://postgres:SENHA@127.0.0.1:5432/frotas
# sem psql (roda num container):
bash migracao/postgres-local/no-docker.sh importar.sh /caminho/frotas-exportacao postgresql://postgres:SENHA@127.0.0.1:5432/frotas
```
No final deve aparecer **"Conferência: todas as tabelas com o mesmo número de linhas da exportação"**.

### Ou começar do zero (sem dados)
```bash
bash migracao/postgres-local/no-docker.sh instalar-banco.sh postgresql://postgres:SENHA@127.0.0.1:5432/frotas
bash migracao/postgres-local/no-docker.sh psql postgresql://postgres:SENHA@127.0.0.1:5432/frotas \
  -v email="'admin@empresa.com.br'" -v senha="'SenhaForte123'" -v nome="'Administrador'" \
  -f /repo/migracao/postgres-local/criar-admin.sql
```

## 3. Usuário do sistema no banco

O app não deve usar o `postgres` (superusuário). Crie o usuário dele:
```bash
bash migracao/postgres-local/no-docker.sh psql postgresql://postgres:SENHA@127.0.0.1:5432/frotas \
  -v senha="'SENHA_DO_APP'" -f /repo/migracao/postgres-local/criar-usuario-app.sql
```
E no `.env`:
```
# banco do Docker (o app enxerga o serviço pelo nome "banco"):
DATABASE_URL=postgresql://frotas_app:SENHA_DO_APP@banco:5432/frotas
# PostgreSQL da empresa:
DATABASE_URL=postgresql://frotas_app:SENHA_DO_APP@ENDERECO_DO_BANCO:5432/frotas
```

## 4. Subir o sistema

```bash
docker compose -f docker-compose.servidor.yml --profile banco up -d --build   # sem --profile banco na Opção B
```

O sistema responde em `http://127.0.0.1:3010`. Publique esse endereço no proxy HTTPS da empresa. Exemplo com Caddy:
```
frotas.empresa.com.br {
    reverse_proxy 127.0.0.1:3010
}
```

### Fotos e documentos do sistema antigo
Copie a pasta `arquivos/` da exportação para dentro do sistema e ajuste o dono dos arquivos:
```bash
docker cp /caminho/frotas-exportacao/arquivos/. frotas:/dados/arquivos/
docker exec -u 0 frotas chown -R app:app /dados/arquivos
```

## 5. Tarefas agendadas (crontab do servidor)

```
# alertas de revisão (diário) e lembretes do checklist (todo minuto; o sistema decide a hora certa)
0 9 * * * curl -fsS -m 60 -H "Authorization: Bearer CRON_SECRET_DO_ENV" http://127.0.0.1:3010/api/cron/alertas >/dev/null
* * * * * curl -fsS -m 50 -H "Authorization: Bearer CRON_SECRET_DO_ENV" http://127.0.0.1:3010/api/cron/lembretes >/dev/null
```

## 6. APK dos celulares

O APK abre um endereço fixo (hoje `https://frotas.209.50.240.59.sslip.io/`).
- **Endereço igual:** se o endereço antigo passar a apontar para o servidor novo, nada muda nos celulares.
- **Endereço novo:** gere um APK novo. No GitHub, abra *Actions → App Android (APK) → Run workflow* e preencha o campo `app_url`.
  Com a **mesma chave de assinatura** (secrets `ANDROID_KEYSTORE_*` do repositório, cópia em `segredos/rodar-chave-apk`
  da exportação), ele instala por cima do atual, sem desinstalar.

## 7. Backup (importante)

São duas coisas para guardar:
- **Banco:** `pg_dump -Fc "postgresql://postgres:SENHA@127.0.0.1:5432/frotas" > frotas-$(date +%F).dump` (todo dia).
- **Fotos:** o volume `frotas-arquivos`, que no servidor fica em `docker volume inspect frotas_frotas-arquivos`, campo
  `Mountpoint`. Ou defina `FROTAS_ARQUIVOS=/caminho/da/pasta` no `.env` para usar uma pasta do servidor.

## 8. Dia a dia

| Tarefa | Comando |
|---|---|
| Atualizar o sistema | `git pull && docker compose -f docker-compose.servidor.yml --profile banco up -d --build` |
| Ver os logs | `docker logs -f frotas` |
| Esqueceram a senha do admin | `criar-admin.sql` (passo 2) com o mesmo e-mail e a senha nova |
| Conferir o banco por dentro | `bash migracao/postgres-local/no-docker.sh psql postgresql://postgres:SENHA@127.0.0.1:5432/frotas` |

## Para quem for mexer no código

- O modo local fica em `src/lib/local/`:
  - `banco.ts`: conexão e papel/usuário por transação;
  - `consulta.ts`: consultas com a mesma interface do Supabase;
  - `sessao.ts` e `usuarios.ts`: login;
  - `arquivos.ts`: fotos e documentos.
- O ponto de troca é `src/lib/supabase/server.ts`, `admin.ts` e `client.ts`. As telas e ações não sabem qual banco está
  por trás.
- Teste da camada de banco contra um PostgreSQL descartável:
  `TEST_DATABASE_URL=postgresql://... npx vitest run src/lib/local`
- Estrutura e dicionário do banco: `migracao/postgres-local/schema-completo.sql` e `migracao/DICIONARIO-DE-DADOS.md`.
