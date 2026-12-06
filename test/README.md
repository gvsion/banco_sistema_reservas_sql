# Suíte de Testes — Sistema de Reserva de Salas e Laboratórios

Esta pasta contém a suíte automatizada de testes do banco de dados PostgreSQL, cobrindo todos os requisitos de **`projeto 2026.2.pdf`** e as decisões registradas em **`docs/`**.

## Estrutura

```text
test/
├── docker-compose.test.yml         # Container PostgreSQL 18 isolado (porta 5433, tmpfs)
├── conftest.py                     # Sobe Docker, aplica sql/*.sql na ordem oficial e limpa ao final
├── requirements.txt                # Dependências Python (pytest, psycopg2-binary)
├── sql/                            # Scripts SQL puros (executáveis no pytest ou no pgAdmin)
│   ├── test_integridade.sql        # Seções 3.1/3.2: tabelas, ENUMs, PK/UK/CHECK, ON DELETE, EXCLUDE gist
│   ├── test_triggers.sql           # Seção 3.3: trg_validar_regras_reserva + trg_auditoria_reserva
│   ├── test_functions.sql          # Seção 3.3: criar_reserva, cancelar_reserva, taxa_ocupacao
│   ├── test_views_seed.sql         # Seção 3.4: views, MV, seed >= 10k e índices
│   └── test_seguranca_role.sql     # Seção 3.5: permissões e bloqueios da role app_reservas
├── test_sql_suite.py               # Executa todos os arquivos em test/sql/*.sql
├── test_concorrencia.py            # Seção 3.5: 2 sessões simultâneas + pg_stat_activity (GiST e FOR NO KEY UPDATE)
├── test_seguranca_conexao.py       # Seções 2 e 3.5: login TCP real como app_reservas + 4 fluxos da aplicação
├── test_consultas_analiticas.py    # Seção 3.4: executa sql/consultas_analiticas.sql real e valida invariantes
└── test_indices_explain.py         # Seção 3.4: REFRESH CONCURRENTLY + EXPLAIN (ANALYZE, BUFFERS) antes/depois
```

---

## Como Executar

### 1. Rodar toda a suíte no container Docker isolado (recomendado)

Certifique-se de que o **Docker Desktop** está em execução. O container usa a porta **`5433`** com armazenamento em memória (`tmpfs`), **sem tocar no seu PostgreSQL local (`5432`)**:

```powershell
pytest test -v
```

### 2. Rodar apenas um módulo específico

```powershell
# Apenas os scripts SQL em test/sql/
pytest test/test_sql_suite.py -v

# Apenas concorrência real com 2 sessões
pytest test/test_concorrencia.py -v

# Apenas segurança / conexão real da role app_reservas
pytest test/test_seguranca_conexao.py -v

# Apenas as 5 consultas analíticas
pytest test/test_consultas_analiticas.py -v

# Apenas índices (EXPLAIN ANALYZE antes/depois) e REFRESH CONCURRENTLY
pytest test/test_indices_explain.py -v
```

### 3. Manter o container ligado após os testes (para inspecionar no pgAdmin)

```powershell
$env:KEEP_TEST_DB = "1"
pytest test -v
# Depois, para encerrar e remover:
docker compose -f test/docker-compose.test.yml down -v
```

### 4. Executar os scripts SQL diretamente no pgAdmin

Todos os arquivos em `test/sql/*.sql` rodam dentro de `BEGIN; ... ROLLBACK;`. Você pode abrir qualquer um deles no **Query Tool** do pgAdmin conectado a um banco já populado e executar sem risco de alterar ou sujar seus dados.
