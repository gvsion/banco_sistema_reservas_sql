# Sistema de Reserva de Salas e Laboratórios

Projeto de banco de dados em **PostgreSQL** para gerenciamento de reservas de salas e laboratórios de uma instituição. A arquitetura segue o princípio de **banco como núcleo**: todas as regras de negócio, validações de conflito, auditoria e controle de acesso ficam no PostgreSQL (*constraints*, *triggers*, *functions*, *views* e *roles*), mantendo a aplicação apenas como uma "casca" sem uso de ORM.

> **Status:** Concluído (Toda a camada PostgreSQL — modelagem, integridade, triggers, functions, views, seed >= 10k, 5 consultas analíticas, 2 índices com comparativo real de `EXPLAIN (ANALYZE, BUFFERS)`, concorrência em 2 sessões e role `app_reservas` — e a aplicação web casca sem ORM em `app/` estão implementadas e validadas por testes automatizados).

---

## Checklist do Projeto

### Modelagem e Integridade Declarativa
- [x] Definição do esquema relacional com 6 tabelas (`usuario`, `sala`, `recurso`, `sala_recurso`, `reserva`, `log_reserva`) — [`sql/schema.sql`](sql/schema.sql)
- [x] Tipos `ENUM` (`tipo_usuario`, `tipo_sala`, `status_reserva`, `operacao_log`), `CHECK`, `UNIQUE`, `NOT NULL` e `FK`s com `ON DELETE` justificado
- [x] Prevenção de sobreposição de horários na mesma sala com `EXCLUDE USING gist` e `tstzrange` (`btree_gist`)
- [x] Justificativa de conformidade com a Terceira Forma Normal (3FN) — [`docs/normalizacao_3fn.md`](docs/normalizacao_3fn.md)
- [x] Registro de decisões técnicas de modelagem — [`docs/decisoes.md`](docs/decisoes.md)

### Programação no Banco
- [x] Trigger de regra de negócio (`trg_validar_regras_reserva`: blocos múltiplos de 2h das `08h–22h` até o dia inteiro, limite de reservas ativas futuras `3 ALUNO` / `5 PROFESSOR` e imutabilidade pós-cancelamento) — [`sql/trigger_regras.sql`](sql/trigger_regras.sql)
- [x] Trigger de auditoria (`trg_auditoria_reserva`) gravando inserções, alterações e cancelamentos em `log_reserva` — [`sql/trigger_auditoria.sql`](sql/trigger_auditoria.sql)
- [x] Function `criar_reserva(...)` com validação transacional (incluindo capacidade da sala e bloqueio de datas passadas) — [`sql/functions.sql`](sql/functions.sql)
- [x] Functions `cancelar_reserva(...)` e `taxa_ocupacao(sala, mes)` — [`sql/functions.sql`](sql/functions.sql)
- [x] Tratamento de erros com `RAISE EXCEPTION` e mensagens claras (incluindo tradução de `exclusion_violation`) — [`sql/trigger_regras.sql`](sql/trigger_regras.sql) e [`sql/functions.sql`](sql/functions.sql)
- [x] Registro de decisões técnicas de programação no banco — [`docs/decisoes_programacao.md`](docs/decisoes_programacao.md)

### Consultas, Massa de Dados e Desempenho
- [x] Views `v_agenda_dia` e `v_reservas_usuario` — [`sql/views_reserva.sql`](sql/views_reserva.sql)
- [x] Materialized View de ocupação mensal (`mv_ocupacao_mensal` + índice único p/ `REFRESH CONCURRENTLY`) — [`sql/views_reserva.sql`](sql/views_reserva.sql)
- [x] Registro de decisões técnicas das views e materialized view — [`docs/decisoes_views.md`](docs/decisoes_views.md)
- [x] 5 consultas analíticas documentadas (`JOIN`, `GROUP BY`/`HAVING`, subconsulta, CTE e *window function*) — [`sql/consultas_analiticas.sql`](sql/consultas_analiticas.sql) e [`docs/consultas_analiticas.md`](docs/consultas_analiticas.md)
- [x] Seed inicial (12 salas/labs, 8 recursos, 30 usuários) + população de >= 10.000 reservas via `generate_series`/`random()` — [`sql/seed_inicial.sql`](sql/seed_inicial.sql) e [`sql/seed_reservas.sql`](sql/seed_reservas.sql)
- [x] Criação de 2 índices com comparativo real de `EXPLAIN (ANALYZE, BUFFERS)` antes e depois — [`sql/indices.sql`](sql/indices.sql) e [`docs/explain_analyze.md`](docs/explain_analyze.md)

### Transações, Concorrência e Segurança
- [x] Roteiro e resultado da demonstração de concorrência com duas sessões simultâneas — [`docs/concorrencia.md`](docs/concorrencia.md)
- [x] Criação da role `app_reservas` com permissão restrita a `EXECUTE` nas functions e `SELECT` nas views (sem acesso direto às tabelas) — [`sql/roles.sql`](sql/roles.sql) e [`docs/decisoes_seguranca_seed.md`](docs/decisoes_seguranca_seed.md)

### Aplicação (Casca sem ORM)
- [x] Listar agenda de uma sala em um dia (consulta à view `v_agenda_dia`) — [`app/main.py`](app/main.py) e [`app/static/`](app/static/)
- [x] Criar reserva (chamada à function `criar_reserva`) — [`app/main.py`](app/main.py) e [`app/static/`](app/static/)
- [x] Cancelar reserva (chamada à function `cancelar_reserva` + view `v_reservas_usuario`) — [`app/main.py`](app/main.py) e [`app/static/`](app/static/)
- [x] Exibir relatório de ocupação por sala no mês (consulta à `mv_ocupacao_mensal` + function `taxa_ocupacao`) — [`app/main.py`](app/main.py) e [`app/static/`](app/static/)

---

## Diagramas Entidade-Relacionamento (DER)

### DER Conceitual

Representação conceitual das entidades do domínio e seus relacionamentos (com cardinalidades `(mín, máx)` e o relacionamento N:N `possui` carregando o atributo descritivo `quantidade`, antes da decomposição em tabela associativa e sem chaves estrangeiras):

```mermaid
flowchart LR
    U["USUARIO<br/>(id_usuario, nome, email, matricula, tipo)"]
    R_REALIZA{"realiza"}
    RES["RESERVA<br/>(id_reserva, data_inicio, data_fim, status, data_criacao)"]
    R_RECEBE{"recebe"}
    S["SALA<br/>(id_sala, codigo, capacidade, tipo)"]
    R_POSSUI{"possui<br/>[quantidade]"}
    REC["RECURSO<br/>(id_recurso, nome, descricao)"]
    R_REGISTRA{"registra"}
    LOG["LOG_RESERVA<br/>(id_log, operacao, descricao, data_operacao)"]

    U ---|"(0,N)"| R_REALIZA
    R_REALIZA ---|"(1,1)"| RES

    S ---|"(0,N)"| R_RECEBE
    R_RECEBE ---|"(1,1)"| RES

    S ---|"(0,N)"| R_POSSUI
    R_POSSUI ---|"(0,N)"| REC

    RES ---|"(1,N)"| R_REGISTRA
    R_REGISTRA ---|"(1,1)"| LOG
```

### DER Lógico (Esquema Relacional)

```mermaid
erDiagram
    usuario ||--o{ reserva : "realiza (1:N)"
    sala ||--o{ reserva : "recebe (1:N)"
    sala ||--o{ sala_recurso : "possui (1:N)"
    recurso ||--o{ sala_recurso : "compoe (1:N)"
    reserva ||--o{ log_reserva : "registra (1:N)"

    usuario {
        serial id_usuario PK
        varchar nome "max 100, NOT NULL"
        varchar email UK "max 150, NOT NULL"
        varchar matricula UK "max 20, NOT NULL"
        tipo_usuario tipo "NOT NULL (ALUNO | PROFESSOR)"
    }

    sala {
        serial id_sala PK
        varchar codigo UK "max 20, NOT NULL"
        integer capacidade "NOT NULL, CHECK (capacidade > 0)"
        tipo_sala tipo "NOT NULL (SALA | LABORATORIO)"
    }

    recurso {
        serial id_recurso PK
        varchar nome UK "max 100, NOT NULL"
        text descricao
    }

    sala_recurso {
        integer id_sala PK,FK "NOT NULL"
        integer id_recurso PK,FK "NOT NULL"
        integer quantidade "NOT NULL, DEFAULT 1, CHECK (quantidade > 0)"
    }

    reserva {
        serial id_reserva PK
        integer id_usuario FK "NOT NULL"
        integer id_sala FK "NOT NULL"
        timestamptz data_inicio "NOT NULL"
        timestamptz data_fim "NOT NULL, CHECK (data_fim > data_inicio)"
        status_reserva status "NOT NULL, DEFAULT ATIVA (ATIVA | CANCELADA)"
        timestamptz data_criacao "NOT NULL, DEFAULT CURRENT_TIMESTAMP"
    }

    log_reserva {
        serial id_log PK
        integer id_reserva FK "NOT NULL"
        operacao_log operacao "NOT NULL (CRIACAO | ALTERACAO | CANCELAMENTO)"
        text descricao
        timestamptz data_operacao "NOT NULL, DEFAULT CURRENT_TIMESTAMP"
    }
```

---

## Estrutura do Repositório

```text
.
├── app/                              # Aplicação web casca (FastAPI + psycopg2 puro, sem ORM)
│   ├── config.py                     # Conexão via .env autenticando como app_reservas
│   ├── db.py                         # Execução SQL pura, captura de RAISE EXCEPTION/SQLSTATE e meta SQL
│   ├── main.py                       # Rotas REST das 4 funcionalidades + entrega do frontend estático
│   ├── schemas.py                    # Payloads JSON sem validação de regra de negócio na aplicação
│   └── static/                       # Frontend HTML5/CSS3/JS Vanilla das 4 funcionalidades + Console SQL retrátil
├── docs/
│   ├── images/                       # Prints coletados no pgAdmin 4 (EXPLAIN ANALYZE e 2 sessões simultâneas)
│   ├── como_rodar.md                 # Guia passo a passo de execução, checklist e troubleshooting
│   ├── concorrencia.md               # Roteiro, prints e resultados da demonstração com 2 sessões simultâneas
│   ├── consultas_analiticas.md       # Documentação das 5 consultas analíticas
│   ├── decisoes.md                   # Decisões técnicas de modelagem e integridade (Fase 1)
│   ├── decisoes_programacao.md       # Decisões técnicas de triggers e functions (Fase 2)
│   ├── decisoes_seguranca_seed.md    # Decisões técnicas de seed (>= 10k) e role app_reservas
│   ├── decisoes_views.md             # Decisões técnicas das views e materialized view (Fase 3)
│   ├── explain_analyze.md            # Comparativo EXPLAIN (ANALYZE, BUFFERS) antes/depois + prints do pgAdmin 4
│   └── normalizacao_3fn.md           # Comprovação de conformidade com a 3FN
├── sql/
│   ├── schema.sql                    # DDL: extensão btree_gist, ENUMs, tabelas e constraints
│   ├── trigger_regras.sql            # Trigger BEFORE: regras de horário, limite futuro e imutabilidade
│   ├── trigger_auditoria.sql         # Trigger AFTER: histórico automático em log_reserva
│   ├── functions.sql                 # Functions da aplicação: criar_reserva, cancelar_reserva e taxa_ocupacao
│   ├── views_reserva.sql             # Views (v_agenda_dia, v_reservas_usuario) e mv_ocupacao_mensal
│   ├── seed_inicial.sql              # Catálogo inicial: 12 salas/labs, 8 recursos, sala_recurso e 30 usuários
│   ├── seed_reservas.sql             # Massa >= 10.000 reservas (generate_series/random) + refresh da MV
│   ├── indices.sql                   # 2 índices B-tree de desempenho (composto + parcial) em reserva
│   ├── roles.sql                     # Role app_reservas (EXECUTE nas functions, SELECT nas views, zero tabelas)
│   └── consultas_analiticas.sql      # 5 consultas analíticas (JOIN, GROUP BY/HAVING, subconsulta, CTE, window)
├── test/                             # Suíte de testes automatizados (scripts SQL + pytest em Docker isolado)
│   ├── docker-compose.test.yml       # Container PostgreSQL 18 isolado (porta 5433, tmpfs)
│   ├── sql/                          # 5 módulos SQL puros (BEGIN/ROLLBACK, rodáveis também no pgAdmin)
│   └── test_*.py                     # Testes de concorrência real, login app_reservas, analíticas e EXPLAIN
└── README.md
```

> **Ordem de execução dos scripts em `sql/`:** `schema.sql` → `trigger_regras.sql` → `trigger_auditoria.sql` → `functions.sql` → `views_reserva.sql` → `seed_inicial.sql` → `seed_reservas.sql` → `indices.sql` → `roles.sql` *(e `consultas_analiticas.sql` para leitura/relatórios)*.
>
> **Execução dos testes automatizados (Docker isolado na porta 5433):** `pytest test -v` — detalhes em [`test/README.md`](test/README.md).

---

## Como Executar a Aplicação Web (`app/`)

> **Guia operacional detalhado (o que precisa estar aberto, pgAdmin, testes e solução de erros):** [`docs/como_rodar.md`](docs/como_rodar.md).

A aplicação utiliza **FastAPI + `psycopg2` com SQL puro (zero ORM)** e serve o frontend institucional diretamente em `http://127.0.0.1:8000`, conectando-se ao PostgreSQL exclusivamente com a role restrita **`app_reservas`**.

### 1. Instalar dependências (se necessário)
```powershell
pip install -r app/requirements.txt
```

### 2A. Conectar no PostgreSQL local (pgAdmin — porta `5432`)
1. Certifique-se de que o serviço PostgreSQL local está ativo e com os scripts de `sql/` aplicados até `roles.sql`.
2. Configure no arquivo `.env` (veja [`.env.example`](.env.example)) o nome do banco criado no pgAdmin:
   ```env
   APP_PGHOST=127.0.0.1
   APP_PGPORT=5432
   APP_PGDATABASE=sistema_reservas
   APP_PGUSER=app_reservas
   APP_PGPASSWORD=app_reservas_123
   ```
3. Inicie o servidor:
   ```powershell
   python -m uvicorn app.main:app --reload
   ```
4. Acesse **`http://127.0.0.1:8000`** no navegador.

### 2B. Alternativa rápida via Docker Desktop (porta `5433`, já populado com >= 10k reservas)
Com o **Docker Desktop** aberto, suba e popule o banco automaticamente com:
```powershell
python test/subir_banco_demo.py
$env:APP_PGPORT="5433"; $env:APP_PGDATABASE="sistema_reservas_test"; python -m uvicorn app.main:app --reload
```
*(Para encerrar o container de demonstração depois: `docker compose -f test/docker-compose.test.yml down -v`)*

---

## Destaques da Arquitetura Atual

- **Prevenção de conflitos no banco (`sem_conflito`):** utiliza a extensão `btree_gist` e `EXCLUDE USING gist (id_sala WITH =, tstzrange(data_inicio, data_fim, '[)') WITH &&) WHERE (status = 'ATIVA')`. O intervalo semiaberto `[)` permite reservas consecutivas (ex.: `08:00–10:00` e `10:00–12:00`), enquanto reservas canceladas liberam o horário automaticamente.
- **Integridade referencial:** `ON DELETE CASCADE` apenas em `sala_recurso(id_sala)` e `ON DELETE RESTRICT` nas demais chaves estrangeiras para preservar histórico de reservas, inventário de recursos e trilha de auditoria em `log_reserva`. Mais detalhes em [`docs/decisoes.md`](docs/decisoes.md).
- **Normalização (3FN):** todas as tabelas estão normalizadas na Terceira Forma Normal, sem atributos multivalorados, dependências parciais ou transitivas. Detalhamento completo em [`docs/normalizacao_3fn.md`](docs/normalizacao_3fn.md).
- **Programação no banco e regras de negócio:** triggers e functions `SECURITY DEFINER` garantem reservas em blocos múltiplos de 2h dentro do expediente (`08h–22h`, permitindo reservar até o dia inteiro `14h` se a sala estiver livre), limite de reservas ativas futuras por perfil (`3 ALUNO` / `5 PROFESSOR` com lock anti-*race condition*), validação de capacidade da sala, auditoria automática em `log_reserva` e cálculo mensal `taxa_ocupacao(sala, mes)` sobre `14h/dia`. Detalhamento completo em [`docs/decisoes_programacao.md`](docs/decisoes_programacao.md).
- **Massa de dados e segurança (`app_reservas`):** geração reprodutível (`setseed`) de `>= 10.000` reservas históricas sem desabilitar triggers (com cancelamentos lógicos auditados e atualização de `mv_ocupacao_mensal`), combinada à role `app_reservas` restrita a `EXECUTE` nas 3 functions públicas e `SELECT` nas 3 views, bloqueando qualquer acesso direto às tabelas. Detalhes em [`docs/decisoes_seguranca_seed.md`](docs/decisoes_seguranca_seed.md) e [`docs/concorrencia.md`](docs/concorrencia.md).
