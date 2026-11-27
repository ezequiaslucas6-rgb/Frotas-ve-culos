# Dicionário de dados — Rodar Gestão de Frotas

Gerado do banco com as 15 migrations aplicadas. Tabelas do schema `public` (dados do sistema); `private` guarda só
funções auxiliares das regras de acesso (RLS) e triggers; `auth.users` são os logins; `storage.objects` o índice dos arquivos.


## abastecimentos

| Coluna | Tipo | Nulo | Padrão | Descrição |
|---|---|---|---|---|
| `id` | uuid | não | `gen_random_uuid()` |  |
| `veiculo_id` | uuid | não |  |  |
| `filial_id` | uuid | não |  |  |
| `motorista_id` | uuid | sim |  |  |
| `registrado_por` | uuid | sim | `auth.uid()` |  |
| `data_abastecimento` | date | não | `CURRENT_DATE` |  |
| `km` | integer | não |  |  |
| `litros` | numeric(9,3) | não |  |  |
| `valor_total` | numeric(12,2) | não |  | Valor líquido pago pelo combustível |
| `preco_litro` | numeric(10,3) | sim | `round((valor_total / litros), 3)` |  |
| `combustivel` | combustivel | não |  |  |
| `tanque_cheio` | boolean | não | `true` |  |
| `posto` | text | sim |  |  |
| `comprovante_url` | text | sim |  |  |
| `observacao` | text | sim |  |  |
| `created_at` | timestamp with time zone | não | `now()` |  |
| `valor_bruto` | numeric(12,2) | sim |  | Valor total do combustível no cupom, antes do desconto |
| `desconto` | numeric(12,2) | não | `0` | Desconto do combustível (valor_total = valor_bruto − desconto) |
| `leitura_cupom` | jsonb | sim |  | Valores lidos da foto do cupom pela leitura automática (conferência) |

**Chaves e restrições:**
- `abastecimentos_desconto_ck`: CHECK ((((valor_bruto IS NULL) AND (desconto = (0)::numeric)) OR ((valor_bruto IS NOT NULL) AND (valor_bruto > (0)::numeric) AND (desconto >= (0)::numeric) AND (desconto < valor_bruto) AND (valor_total = (valor_bruto - desconto)))))
- `abastecimentos_filial_fk`: FOREIGN KEY (filial_id) REFERENCES filiais(id) ON DELETE RESTRICT
- `abastecimentos_km_check`: CHECK ((km >= 0))
- `abastecimentos_leitura_ck`: CHECK (((leitura_cupom IS NULL) OR ((jsonb_typeof(leitura_cupom) = 'object'::text) AND (pg_column_size(leitura_cupom) <= 8192))))
- `abastecimentos_litros_check`: CHECK (((litros > (0)::numeric) AND (litros <= (5000)::numeric)))
- `abastecimentos_motorista_fk`: FOREIGN KEY (motorista_id, filial_id) REFERENCES motoristas(id, filial_id)
- `abastecimentos_observacao_check`: CHECK ((char_length(observacao) <= 1000))
- `abastecimentos_pkey`: PRIMARY KEY (id)
- `abastecimentos_posto_check`: CHECK ((char_length(posto) <= 120))
- `abastecimentos_registrado_por_fkey`: FOREIGN KEY (registrado_por) REFERENCES profiles(id) ON DELETE SET NULL
- `abastecimentos_valor_total_check`: CHECK ((valor_total > (0)::numeric))
- `abastecimentos_veiculo_fk`: FOREIGN KEY (veiculo_id, filial_id) REFERENCES veiculos(id, filial_id)

**Regras de acesso (RLS):** `abastecimentos_admin_delete` (DELETE), `abastecimentos_admin_update` (UPDATE), `abastecimentos_insert` (INSERT), `abastecimentos_select` (SELECT)

## checklist_fotos

| Coluna | Tipo | Nulo | Padrão | Descrição |
|---|---|---|---|---|
| `id` | uuid | não | `gen_random_uuid()` |  |
| `checklist_id` | uuid | não |  |  |
| `categoria_foto` | text | não |  |  |
| `foto_url` | text | não |  |  |
| `observacao` | text | sim |  |  |
| `severidade` | checklist_status | não | `'ok'::checklist_status` |  |
| `marcadores` | jsonb | não | `'[]'::jsonb` |  |
| `created_at` | timestamp with time zone | não | `now()` |  |

**Chaves e restrições:**
- `checklist_fotos_checklist_id_categoria_foto_key`: UNIQUE (checklist_id, categoria_foto)
- `checklist_fotos_checklist_id_fkey`: FOREIGN KEY (checklist_id) REFERENCES checklists(id) ON DELETE CASCADE
- `checklist_fotos_item_fk`: FOREIGN KEY (categoria_foto) REFERENCES checklist_itens(codigo) ON UPDATE CASCADE ON DELETE RESTRICT
- `checklist_fotos_marcadores_check`: CHECK ((jsonb_typeof(marcadores) = 'array'::text))
- `checklist_fotos_pkey`: PRIMARY KEY (id)

**Regras de acesso (RLS):** `checklist_fotos_admin_delete` (DELETE), `checklist_fotos_admin_update` (UPDATE), `checklist_fotos_insert` (INSERT), `checklist_fotos_select` (SELECT)

## checklist_itens

| Coluna | Tipo | Nulo | Padrão | Descrição |
|---|---|---|---|---|
| `codigo` | text | não |  |  |
| `nome` | text | não |  |  |
| `grupo` | text | não |  |  |
| `instrucao` | text | sim |  |  |
| `pergunta` | text | sim |  |  |
| `ordem` | integer | não |  |  |
| `condicional` | boolean | não | `false` |  |
| `ativo` | boolean | não | `true` |  |

**Chaves e restrições:**
- `checklist_itens_codigo_check`: CHECK ((codigo ~ '^[a-z0-9_]{2,40}$'::text))
- `checklist_itens_grupo_check`: CHECK ((char_length(btrim(grupo)) >= 2))
- `checklist_itens_nome_check`: CHECK ((char_length(btrim(nome)) >= 2))
- `checklist_itens_pergunta_chk`: CHECK (((NOT condicional) OR (pergunta IS NOT NULL)))
- `checklist_itens_pkey`: PRIMARY KEY (codigo)

**Regras de acesso (RLS):** `checklist_itens_admin_delete` (DELETE), `checklist_itens_admin_insert` (INSERT), `checklist_itens_admin_update` (UPDATE), `checklist_itens_select` (SELECT)

## checklist_modelo

| Coluna | Tipo | Nulo | Padrão | Descrição |
|---|---|---|---|---|
| `tipo` | checklist_tipo | não |  |  |
| `item` | text | não |  |  |

**Chaves e restrições:**
- `checklist_modelo_item_fkey`: FOREIGN KEY (item) REFERENCES checklist_itens(codigo) ON UPDATE CASCADE ON DELETE CASCADE
- `checklist_modelo_pkey`: PRIMARY KEY (tipo, item)

**Regras de acesso (RLS):** `checklist_modelo_admin_delete` (DELETE), `checklist_modelo_admin_insert` (INSERT), `checklist_modelo_select` (SELECT)

## checklist_rascunhos

| Coluna | Tipo | Nulo | Padrão | Descrição |
|---|---|---|---|---|
| `user_id` | uuid | não | `auth.uid()` |  |
| `dados` | jsonb | não |  |  |
| `atualizado_em` | timestamp with time zone | não | `now()` |  |

**Chaves e restrições:**
- `checklist_rascunhos_dados_check`: CHECK ((jsonb_typeof(dados) = 'object'::text))
- `checklist_rascunhos_pkey`: PRIMARY KEY (user_id)
- `checklist_rascunhos_user_id_fkey`: FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE

**Regras de acesso (RLS):** `rascunhos_dono` (ALL)

## checklists

| Coluna | Tipo | Nulo | Padrão | Descrição |
|---|---|---|---|---|
| `id` | uuid | não | `gen_random_uuid()` |  |
| `veiculo_id` | uuid | não |  |  |
| `motorista_id` | uuid | não |  |  |
| `filial_id` | uuid | não |  |  |
| `supervisor_id` | uuid | sim | `auth.uid()` |  |
| `data_envio` | timestamp with time zone | não | `now()` |  |
| `observacoes_gerais` | text | sim |  |  |
| `status` | checklist_status | não | `'ok'::checklist_status` |  |
| `km_registro` | integer | sim |  |  |
| `tipo` | checklist_tipo | não | `'diario'::checklist_tipo` |  |
| `respostas` | jsonb | não | `'{}'::jsonb` |  |

**Chaves e restrições:**
- `checklists_avaria_critica`: TRIGGER DEFERRABLE INITIALLY DEFERRED
- `checklists_filial_fk`: FOREIGN KEY (filial_id) REFERENCES filiais(id) ON DELETE RESTRICT
- `checklists_km_registro_check`: CHECK ((km_registro >= 0))
- `checklists_motorista_fk`: FOREIGN KEY (motorista_id, filial_id) REFERENCES motoristas(id, filial_id)
- `checklists_pkey`: PRIMARY KEY (id)
- `checklists_respostas_chk`: CHECK ((jsonb_typeof(respostas) = 'object'::text))
- `checklists_supervisor_id_fkey`: FOREIGN KEY (supervisor_id) REFERENCES profiles(id) ON DELETE SET NULL
- `checklists_veiculo_fk`: FOREIGN KEY (veiculo_id, filial_id) REFERENCES veiculos(id, filial_id)

**Regras de acesso (RLS):** `checklists_admin_delete` (DELETE), `checklists_admin_update` (UPDATE), `checklists_insert` (INSERT), `checklists_insert_motorista` (INSERT), `checklists_select` (SELECT), `checklists_select_motorista` (SELECT)

## filiais

| Coluna | Tipo | Nulo | Padrão | Descrição |
|---|---|---|---|---|
| `id` | uuid | não | `gen_random_uuid()` |  |
| `nome_cidade` | text | não |  |  |
| `uf` | character(2) | não |  |  |
| `created_at` | timestamp with time zone | não | `now()` |  |

**Chaves e restrições:**
- `filiais_nome_cidade_check`: CHECK ((char_length(btrim(nome_cidade)) >= 2))
- `filiais_nome_cidade_uf_key`: UNIQUE (nome_cidade, uf)
- `filiais_pkey`: PRIMARY KEY (id)
- `filiais_uf_check`: CHECK ((uf ~ '^[A-Z]{2}$'::text))

**Regras de acesso (RLS):** `filiais_admin_delete` (DELETE), `filiais_admin_insert` (INSERT), `filiais_admin_update` (UPDATE), `filiais_select` (SELECT), `filiais_select_motorista` (SELECT)

## liberacoes_diarias

| Coluna | Tipo | Nulo | Padrão | Descrição |
|---|---|---|---|---|
| `veiculo_id` | uuid | não |  |  |
| `filial_id` | uuid | não |  |  |
| `dia` | date | não |  |  |
| `liberado` | boolean | não |  |  |
| `observacao` | text | sim |  |  |
| `decidido_por` | uuid | sim |  |  |
| `decidido_em` | timestamp with time zone | não | `now()` |  |

**Chaves e restrições:**
- `liberacoes_diarias_decidido_por_fkey`: FOREIGN KEY (decidido_por) REFERENCES profiles(id) ON DELETE SET NULL
- `liberacoes_diarias_observacao_check`: CHECK (((observacao IS NULL) OR (char_length(observacao) <= 300)))
- `liberacoes_diarias_pkey`: PRIMARY KEY (veiculo_id, dia)
- `liberacoes_diarias_veiculo_fk`: FOREIGN KEY (veiculo_id, filial_id) REFERENCES veiculos(id, filial_id) ON DELETE CASCADE

**Regras de acesso (RLS):** `liberacoes_diarias_select` (SELECT)

## manutencoes

| Coluna | Tipo | Nulo | Padrão | Descrição |
|---|---|---|---|---|
| `id` | uuid | não | `gen_random_uuid()` |  |
| `veiculo_id` | uuid | não |  |  |
| `filial_id` | uuid | não |  |  |
| `tipo` | manutencao_tipo | não |  |  |
| `custo` | numeric(12,2) | não | `0` |  |
| `descricao` | text | não |  |  |
| `km_registro` | integer | não |  |  |
| `data_manutencao` | date | não | `CURRENT_DATE` |  |
| `status_alerta` | alerta_status | não | `'ok'::alerta_status` |  |
| `proxima_revisao_km` | integer | sim |  |  |
| `proxima_revisao_data` | date | sim |  |  |
| `fornecedor` | text | sim |  |  |
| `created_by` | uuid | sim | `auth.uid()` |  |
| `created_at` | timestamp with time zone | não | `now()` |  |
| `situacao` | manutencao_situacao | não | `'concluida'::manutencao_situacao` |  |
| `checklist_id` | uuid | sim |  |  |
| `concluida_em` | timestamp with time zone | sim |  |  |
| `concluida_por` | uuid | sim |  |  |

**Chaves e restrições:**
- `manutencoes_checklist_id_fkey`: FOREIGN KEY (checklist_id) REFERENCES checklists(id) ON DELETE SET NULL
- `manutencoes_concluida_por_fkey`: FOREIGN KEY (concluida_por) REFERENCES profiles(id) ON DELETE SET NULL
- `manutencoes_created_by_fkey`: FOREIGN KEY (created_by) REFERENCES profiles(id) ON DELETE SET NULL
- `manutencoes_custo_check`: CHECK ((custo >= (0)::numeric))
- `manutencoes_descricao_check`: CHECK ((char_length(btrim(descricao)) >= 3))
- `manutencoes_filial_fk`: FOREIGN KEY (filial_id) REFERENCES filiais(id) ON DELETE RESTRICT
- `manutencoes_km_registro_check`: CHECK ((km_registro >= 0))
- `manutencoes_pkey`: PRIMARY KEY (id)
- `manutencoes_proxima_revisao_km_check`: CHECK ((proxima_revisao_km >= 0))
- `manutencoes_veiculo_fk`: FOREIGN KEY (veiculo_id, filial_id) REFERENCES veiculos(id, filial_id)

**Regras de acesso (RLS):** `manutencoes_admin_delete` (DELETE), `manutencoes_insert` (INSERT), `manutencoes_select` (SELECT), `manutencoes_update` (UPDATE)

## motoristas

| Coluna | Tipo | Nulo | Padrão | Descrição |
|---|---|---|---|---|
| `id` | uuid | não | `gen_random_uuid()` |  |
| `filial_id` | uuid | não |  |  |
| `nome` | text | não |  |  |
| `cpf` | text | sim |  |  |
| `email` | text | não |  |  |
| `whatsapp` | text | sim |  |  |
| `cnh` | text | sim |  |  |
| `status` | motorista_status | não | `'ativo'::motorista_status` |  |
| `created_at` | timestamp with time zone | não | `now()` |  |
| `user_id` | uuid | sim |  |  |
| `cnh_categoria` | text | sim |  |  |
| `cnh_validade` | date | sim |  |  |
| `cnh_primeira_habilitacao` | date | sim |  |  |
| `cnh_emissao` | date | sim |  |  |
| `cnh_uf` | character(2) | sim |  |  |
| `cnh_ear` | boolean | não | `false` |  |
| `cnh_observacoes` | text | sim |  |  |
| `cnh_frente_url` | text | sim |  |  |
| `cnh_verso_url` | text | sim |  |  |
| `folgas_fim_semana` | date[] | não | `'{}'::date[]` |  |

**Chaves e restrições:**
- `motoristas_cnh_categoria_check`: CHECK ((cnh_categoria ~ '^(ACC\|A\|B\|C\|D\|E\|AB\|AC\|AD\|AE)$'::text))
- `motoristas_cnh_check`: CHECK ((cnh ~ '^[0-9]{11}$'::text))
- `motoristas_cnh_datas_chk`: CHECK ((((cnh_validade IS NULL) OR (cnh_emissao IS NULL) OR (cnh_validade > cnh_emissao)) AND ((cnh_emissao IS NULL) OR (cnh_primeira_habilitacao IS NULL) OR (cnh_emissao >= cnh_primeira_habilitacao))))
- `motoristas_cnh_observacoes_check`: CHECK ((char_length(cnh_observacoes) <= 500))
- `motoristas_cnh_uf_check`: CHECK ((cnh_uf ~ '^[A-Z]{2}$'::text))
- `motoristas_cpf_check`: CHECK ((cpf ~ '^[0-9]{11}$'::text))
- `motoristas_email_check`: CHECK ((email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'::text))
- `motoristas_filial_id_cpf_key`: UNIQUE (filial_id, cpf)
- `motoristas_filial_id_fkey`: FOREIGN KEY (filial_id) REFERENCES filiais(id) ON DELETE RESTRICT
- `motoristas_folgas_chk`: CHECK ((cardinality(folgas_fim_semana) <= 60))
- `motoristas_id_filial_id_key`: UNIQUE (id, filial_id)
- `motoristas_nome_check`: CHECK ((char_length(btrim(nome)) >= 2))
- `motoristas_pkey`: PRIMARY KEY (id)
- `motoristas_user_id_fkey`: FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE SET NULL
- `motoristas_user_id_key`: UNIQUE (user_id)
- `motoristas_whatsapp_check`: CHECK ((whatsapp ~ '^55[0-9]{10,11}$'::text))

**Regras de acesso (RLS):** `motoristas_admin_delete` (DELETE), `motoristas_insert` (INSERT), `motoristas_select` (SELECT), `motoristas_select_proprio` (SELECT), `motoristas_update` (UPDATE)

## profiles

| Coluna | Tipo | Nulo | Padrão | Descrição |
|---|---|---|---|---|
| `id` | uuid | não |  |  |
| `nome` | text | não |  |  |
| `role` | user_role | não | `'supervisor'::user_role` |  |
| `filial_id` | uuid | sim |  |  |
| `created_at` | timestamp with time zone | não | `now()` |  |
| `avatar_url` | text | sim |  |  |

**Chaves e restrições:**
- `profiles_filial_id_fkey`: FOREIGN KEY (filial_id) REFERENCES filiais(id) ON DELETE RESTRICT
- `profiles_id_fkey`: FOREIGN KEY (id) REFERENCES auth.users(id) ON DELETE CASCADE
- `profiles_nome_check`: CHECK ((char_length(btrim(nome)) >= 2))
- `profiles_pkey`: PRIMARY KEY (id)
- `profiles_role_filial_chk`: CHECK ((((role = 'admin'::user_role) AND (filial_id IS NULL)) OR ((role = ANY (ARRAY['supervisor'::user_role, 'motorista'::user_role])) AND (filial_id IS NOT NULL))))

**Regras de acesso (RLS):** `profiles_admin_delete` (DELETE), `profiles_admin_insert` (INSERT), `profiles_admin_update` (UPDATE), `profiles_select` (SELECT)

## push_disparos

| Coluna | Tipo | Nulo | Padrão | Descrição |
|---|---|---|---|---|
| `momento` | text | não |  |  |
| `dia` | date | não |  |  |
| `iniciado_em` | timestamp with time zone | não | `now()` |  |
| `concluido_em` | timestamp with time zone | sim |  |  |
| `enviados` | integer | não | `0` |  |

**Chaves e restrições:**
- `push_disparos_momento_check`: CHECK ((momento = ANY (ARRAY['0800'::text, '0830'::text])))
- `push_disparos_pkey`: PRIMARY KEY (momento, dia)

## push_dispositivos

| Coluna | Tipo | Nulo | Padrão | Descrição |
|---|---|---|---|---|
| `id` | uuid | não | `gen_random_uuid()` |  |
| `user_id` | uuid | não |  |  |
| `tipo` | text | não |  |  |
| `destino` | text | não |  |  |
| `chave_p256dh` | text | sim |  |  |
| `chave_auth` | text | sim |  |  |
| `user_agent` | text | sim |  |  |
| `criado_em` | timestamp with time zone | não | `now()` |  |
| `atualizado_em` | timestamp with time zone | não | `now()` |  |
| `ultimo_envio_em` | timestamp with time zone | sim |  |  |

**Chaves e restrições:**
- `push_dispositivos_destino_check`: CHECK (((char_length(destino) >= 20) AND (char_length(destino) <= 4000)))
- `push_dispositivos_destino_key`: UNIQUE (destino)
- `push_dispositivos_pkey`: PRIMARY KEY (id)
- `push_dispositivos_tipo_check`: CHECK ((tipo = ANY (ARRAY['web'::text, 'fcm'::text])))
- `push_dispositivos_user_agent_check`: CHECK ((char_length(user_agent) <= 300))
- `push_dispositivos_user_id_fkey`: FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE
- `push_dispositivos_web_chaves_chk`: CHECK (((tipo <> 'web'::text) OR ((chave_p256dh IS NOT NULL) AND (chave_auth IS NOT NULL))))

## veiculo_bloqueios

| Coluna | Tipo | Nulo | Padrão | Descrição |
|---|---|---|---|---|
| `id` | uuid | não | `gen_random_uuid()` |  |
| `veiculo_id` | uuid | não |  |  |
| `filial_id` | uuid | não |  |  |
| `checklist_id` | uuid | sim |  |  |
| `manutencao_id` | uuid | sim |  |  |
| `motivo` | text | não |  |  |
| `bloqueado_em` | timestamp with time zone | não | `now()` |  |
| `liberado_em` | timestamp with time zone | sim |  |  |
| `liberado_por` | uuid | sim |  |  |
| `liberacao` | text | sim |  |  |
| `liberacao_obs` | text | sim |  |  |

**Chaves e restrições:**
- `veiculo_bloqueios_checklist_id_fkey`: FOREIGN KEY (checklist_id) REFERENCES checklists(id) ON DELETE SET NULL
- `veiculo_bloqueios_liberacao_check`: CHECK ((liberacao = ANY (ARRAY['conserto'::text, 'responsavel'::text])))
- `veiculo_bloqueios_liberacao_chk`: CHECK (((liberado_em IS NULL) = (liberacao IS NULL)))
- `veiculo_bloqueios_liberado_por_fkey`: FOREIGN KEY (liberado_por) REFERENCES profiles(id) ON DELETE SET NULL
- `veiculo_bloqueios_manutencao_id_fkey`: FOREIGN KEY (manutencao_id) REFERENCES manutencoes(id) ON DELETE SET NULL
- `veiculo_bloqueios_pkey`: PRIMARY KEY (id)
- `veiculo_bloqueios_veiculo_fk`: FOREIGN KEY (veiculo_id, filial_id) REFERENCES veiculos(id, filial_id) ON DELETE CASCADE

**Regras de acesso (RLS):** `veiculo_bloqueios_select` (SELECT)

## veiculos

| Coluna | Tipo | Nulo | Padrão | Descrição |
|---|---|---|---|---|
| `id` | uuid | não | `gen_random_uuid()` |  |
| `filial_id` | uuid | não |  |  |
| `placa` | text | não |  |  |
| `marca` | text | sim |  |  |
| `modelo` | text | sim |  |  |
| `ano` | smallint | sim |  |  |
| `documento_url` | text | sim |  |  |
| `foto_geral_url` | text | sim |  |  |
| `km_atual` | integer | não | `0` |  |
| `intervalo_revisao_km` | integer | não | `10000` |  |
| `intervalo_revisao_dias` | integer | não | `180` |  |
| `proxima_revisao_km` | integer | sim |  |  |
| `proxima_revisao_data` | date | sim |  |  |
| `created_at` | timestamp with time zone | não | `now()` |  |
| `motorista_id` | uuid | sim |  |  |

**Chaves e restrições:**
- `veiculos_ano_check`: CHECK (((ano >= 1950) AND (ano <= 2100)))
- `veiculos_filial_id_fkey`: FOREIGN KEY (filial_id) REFERENCES filiais(id) ON DELETE RESTRICT
- `veiculos_id_filial_id_key`: UNIQUE (id, filial_id)
- `veiculos_intervalo_revisao_dias_check`: CHECK ((intervalo_revisao_dias > 0))
- `veiculos_intervalo_revisao_km_check`: CHECK ((intervalo_revisao_km > 0))
- `veiculos_km_atual_check`: CHECK ((km_atual >= 0))
- `veiculos_motorista_fk`: FOREIGN KEY (motorista_id, filial_id) REFERENCES motoristas(id, filial_id) ON DELETE SET NULL (motorista_id)
- `veiculos_pkey`: PRIMARY KEY (id)
- `veiculos_placa_check`: CHECK ((placa ~ '^[A-Z]{3}[0-9][A-Z0-9][0-9]{2}$'::text))
- `veiculos_placa_key`: UNIQUE (placa)
- `veiculos_proxima_revisao_km_check`: CHECK ((proxima_revisao_km >= 0))

**Regras de acesso (RLS):** `veiculos_admin_delete` (DELETE), `veiculos_insert` (INSERT), `veiculos_select` (SELECT), `veiculos_select_motorista` (SELECT), `veiculos_update` (UPDATE)

## Tipos (enums)

- `alerta_status`: ok, proximo, vencido
- `checklist_status`: ok, atencao, critico
- `checklist_tipo`: diario, semanal, mensal
- `combustivel`: gasolina, gasolina_aditivada, etanol, diesel_s10, diesel_s500, gnv
- `manutencao_situacao`: aberta, concluida
- `manutencao_tipo`: preventiva, corretiva
- `motorista_status`: ativo, inativo, afastado, ferias
- `user_role`: admin, supervisor, motorista

## View

- `vw_veiculos_painel`: um registro por veículo com a situação para o painel (último checklist, revisão, bloqueio, decisão diária, folga do motorista).

## Funções chamadas pelo sistema (RPC)

- `atualizar_meu_perfil(p_nome text, p_avatar_url text)`
- `decidir_liberacao_diaria(p_veiculo_id uuid, p_liberado boolean, p_observacao text)`
- `definir_modelo_checklist(p_tipo checklist_tipo, p_itens text[])`
- `liberar_veiculo(p_veiculo_id uuid, p_motivo text)`
- `salvar_checklist(p_id uuid, p_tipo checklist_tipo, p_veiculo_id uuid, p_motorista_id uuid, p_observacoes text, p_km integer, p_fotos jsonb, p_respostas jsonb)`

## Arquivos (buckets)

- `abastecimentos` (limite 5 MB): image/jpeg, image/png, image/webp
- `checklists` (limite 5 MB): image/jpeg, image/png, image/webp
- `motoristas` (limite 10 MB): image/jpeg, image/png, image/webp, application/pdf
- `perfis` (limite 2 MB): image/jpeg, image/png, image/webp
- `veiculos` (limite 10 MB): image/jpeg, image/png, image/webp, application/pdf
