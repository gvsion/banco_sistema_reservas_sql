# Guia Completo — Como Rodar Tudo e Checklist de Funcionamento

Este documento explica passo a passo **o que precisa estar instalado, aberto, conectado e rodando** para que o banco de dados PostgreSQL, o backend FastAPI (sem ORM), o frontend web e o pgAdmin funcionem juntos sem erros — ideal para consulta rápida antes da apresentação do projeto.

---

## 1. Visão Geral: O Que Precisa Estar Aberto ao Mesmo Tempo?

Para a aplicação funcionar de ponta a ponta, **3 coisas** precisam estar ativas simultaneamente (e uma **4ª opcional** para mostrar os bastidores do banco ao professor):

| Componente | O que precisa estar aberto/ativo? | Porta | Papel no sistema |
|---|---|---|---|
| **1. Banco PostgreSQL** | **Docker Desktop** (com container `reservas_pg_test` populado) **OU** serviço **PostgreSQL local** do Windows | `5433` (Docker) ou `5432` (Local) | Núcleo do sistema: tabelas, constraints GiST, triggers, functions, views e role `app_reservas` |
| **2. Servidor da Aplicação** | **1 terminal PowerShell** rodando `python -m uvicorn app.main:app --reload` *(não fechar enquanto estiver usando!)* | `8000` | API casca (`psycopg2` puro, sem ORM) + servidor dos arquivos do frontend |
| **3. Navegador Web** | Chrome / Edge / Firefox aberto em **`http://127.0.0.1:8000`** | `8000` | Interface visual das 4 funcionalidades + Console SQL |
| **4. pgAdmin 4** *(opcional, recomendado na apresentação)* | Conectado no mesmo banco (`Reservas Docker Test` na `5433` ou local na `5432`) como `postgres` | `5433` ou `5432` | Mostrar `log_reserva`, `consultas_analiticas.sql`, `EXPLAIN ANALYZE` e concorrência em 2 sessões |

---

## 2. Pré-requisitos Únicos (Só precisa fazer 1 vez na máquina)

No terminal PowerShell, na pasta raiz do projeto (`banco_sistema_reservas_sql`), instale as dependências Python caso ainda não estejam instaladas:

```powershell
pip install -r app/requirements.txt
pip install -r test/requirements.txt
```

---

## 3. Modo A (Recomendado — Igual ao seu ambiente atual): Rodando com Docker (`5433`)

Este é o modo mais prático e confiável para a apresentação, pois sobe um PostgreSQL 18 limpo e aplica automaticamente todos os 9 scripts de `sql/` (incluindo as **>= 10.000 reservas** e a role **`app_reservas`**).

> **ATENÇÃO IMPORTANTE (`tmpfs`):**
> O container definido em [`test/docker-compose.test.yml`](../test/docker-compose.test.yml) usa armazenamento em memória RAM (`tmpfs`) para máxima velocidade. Isso significa que **toda vez que você reiniciar o computador ou parar o container no Docker Desktop, o banco volta vazio**.
> Por isso, sempre que abrir o Docker Desktop para testar ou apresentar, **rode o Passo 2 abaixo (`python test/subir_banco_demo.py`)**! Ele leva ~10 segundos e deixa tudo 100% populado.

### Passo 1 — Abrir o Docker Desktop
1. Abra o aplicativo **Docker Desktop** no Windows.
2. Aguarde o ícone da baleia parar de animar (status **"Engine running"** no canto inferior esquerdo).

### Passo 2 — Subir e popular o banco automaticamente
Em um terminal PowerShell na raiz do projeto, execute:

```powershell
python test/subir_banco_demo.py
```

Você verá a saída:
- `1/3 Subindo container PostgreSQL 18 de demonstração na porta 5433...`
- `2/3 Executando todos os scripts de sql/ na ordem oficial...` (`schema.sql` até `roles.sql`)
- `3/3 Banco de demonstração pronto em 127.0.0.1:5433/sistema_reservas_test!`

### Passo 3 — Conferir o arquivo `.env`
Garanta que o arquivo `.env` na raiz do projeto contenha exatamente:

```env
APP_PGHOST=127.0.0.1
APP_PGPORT=5433
APP_PGDATABASE=sistema_reservas_test
APP_PGUSER=app_reservas
APP_PGPASSWORD=app_reservas_123
```

### Passo 4 — Iniciar o Backend + Frontend (`uvicorn`)
No terminal PowerShell (na raiz do projeto), execute e **deixe este terminal aberto**:

```powershell
python -m uvicorn app.main:app --reload
```

Aguarde aparecer:
`Uvicorn running on http://127.0.0.1:8000 (Press CTRL+C to quit)`

### Passo 5 — Abrir o Frontend no Navegador
1. Acesse **`http://127.0.0.1:8000`**.
2. Verifique no canto superior direito se o badge está **verde**:
   **`● app_reservas @ sistema_reservas_test`**.
3. Se estiver verde, tudo está conectado e pronto!

### Passo 6 — Conectar o pgAdmin 4 nesse mesmo banco (para mostrar os bastidores)
No **pgAdmin 4**, seu servidor **`Reservas Docker Test`** conecta exatamente nesse container com os dados:
- **Host name/address:** `127.0.0.1`
- **Port:** `5433`
- **Maintenance database:** `sistema_reservas_test`
- **Username:** `postgres` *(administrador, para poder ver `log_reserva` e tabelas que `app_reservas` não pode acessar)*
- **Password:** `postgres_test`

---

## 4. Modo B (Alternativa sem Docker): PostgreSQL 18 Local do Windows (`5432`)

Use este modo caso queira rodar diretamente no serviço PostgreSQL instalado no Windows (sem abrir o Docker Desktop), com dados persistentes em disco.

1. **Garantir que o serviço PostgreSQL do Windows está rodando** (porta `5432`).
2. **Criar e popular o banco `sistema_reservas` (só precisa fazer 1 vez):**
   ```powershell
   $env:PGPASSWORD = "SUA_SENHA_DO_POSTGRES_LOCAL"
   & "C:\Program Files\PostgreSQL\18\bin\psql.exe" -h 127.0.0.1 -p 5432 -U postgres -d postgres -c "CREATE DATABASE sistema_reservas;"
   foreach ($s in "schema.sql","trigger_regras.sql","trigger_auditoria.sql","functions.sql","views_reserva.sql","seed_inicial.sql","seed_reservas.sql","indices.sql","roles.sql") {
       & "C:\Program Files\PostgreSQL\18\bin\psql.exe" -h 127.0.0.1 -p 5432 -U postgres -d sistema_reservas -v ON_ERROR_STOP=1 -f "sql/$s"
   }
   Remove-Item Env:\PGPASSWORD
   ```
   *(Obs.: se você já executou esses scripts manualmente pelo pgAdmin em outro database, apenas garanta que [`sql/roles.sql`](../sql/roles.sql) também foi executado dentro dele).*
3. **Ajustar o `.env` para a porta `5432`:**
   ```env
   APP_PGHOST=127.0.0.1
   APP_PGPORT=5432
   APP_PGDATABASE=sistema_reservas
   APP_PGUSER=app_reservas
   APP_PGPASSWORD=app_reservas_123
   ```
4. **Subir o servidor e abrir no navegador:**
   ```powershell
   python -m uvicorn app.main:app --reload
   ```
   Acesse **`http://127.0.0.1:8000`** e confirme o badge verde **`● app_reservas @ sistema_reservas`**.

---

## 5. Como Rodar os Testes Automatizados (`pytest`)

Abra um **segundo terminal PowerShell** (para não interromper o `uvicorn` caso ele esteja rodando):

### A) Se o banco `sistema_reservas_test` (`5433`) JÁ estiver rodando e aberto no pgAdmin/Frontend
Use `TEST_PG_EXTERNAL="1"` para rodar todos os testes **sem derrubar nem resetar** o seu container atual:

```powershell
$env:TEST_PG_EXTERNAL = "1"
python -m pytest test -v
```

### B) Se quiser que o `pytest` suba um container do zero, teste tudo e limpe ao final
*(Com o Docker Desktop aberto)*:

```powershell
Remove-Item Env:\TEST_PG_EXTERNAL -ErrorAction SilentlyContinue
python -m pytest test -v
```
> **Cuidado:** ao terminar sem `KEEP_TEST_DB=1` ou `TEST_PG_EXTERNAL=1`, o `pytest` executa `docker compose down -v` para limpar o ambiente. Se quiser continuar usando o frontend depois, basta rodar `python test/subir_banco_demo.py` novamente.

---

## 6. Roteiro Rápido para o Dia da Apresentação Oral

Com **Docker Desktop**, **`uvicorn`** (`http://127.0.0.1:8000`) e **pgAdmin 4** abertos:

1. **Segurança (`app_reservas`) e Zero ORM:**
   - Mostre o badge verde **`app_reservas @ sistema_reservas_test`** no topo e abra a gaveta **Console SQL** na parte inferior da tela para mostrar os comandos `SELECT` puros executados via `psycopg2`.
2. **Funcionalidade 1 — Agenda da Sala (`v_agenda_dia`):**
   - Na **Aba 1**, selecione `SALA-101` em **Amanhã (D+1)** para mostrar os blocos ocupados e livres em tempo real.
3. **Funcionalidade 2 — Criar Reserva e Regras no Banco (`criar_reserva` + Triggers + GiST):**
   - Clique em **+ Reservar este bloco** em um horário livre (ex.: `12:00–14:00`), confirme a criação e mostre que ela já aparece na agenda.
   - Use os botões laterais **"Testar Regras de Negócio do PostgreSQL"** (conflito `23P01`, capacidade `250`, horário ímpar `09:00–11:00`, fora do expediente `06:00–08:00`, data passada e 4ª reserva futura de `ALU2026001`) para provar que **a aplicação não valida nada** e apenas repassa o `RAISE EXCEPTION` do banco.
4. **Funcionalidade 3 — Cancelamento Lógico e Auditoria (`cancelar_reserva` + `v_reservas_usuario`):**
   - Na **Aba 3**, troque o usuário ativo no topo e tente cancelar a reserva recém-criada por outro usuário (o banco bloqueará: *"Apenas o titular pode cancelar..."*).
   - Volte para o titular, cancele a reserva e mostre no **pgAdmin** (`SELECT * FROM log_reserva ORDER BY id_log DESC LIMIT 5;`) os registros automáticos de `CRIACAO` e `CANCELAMENTO`.
5. **Funcionalidade 4 — Relatório de Ocupação Mensal (`mv_ocupacao_mensal` vs. `taxa_ocupacao`):**
   - Na **Aba 4**, mostre o ranking pré-computado da Materialized View, destaque a **`SALA-301` com `0.00%` (OCIOSA)** no último mês fechado e clique no botão **Function** para comparar com o cálculo instantâneo de `SELECT taxa_ocupacao(id_sala, mes)`.
6. **Concorrência em 2 Sessões e Consultas Analíticas (no pgAdmin):**
   - Siga o roteiro de 2 abas do Query Tool documentado em [`docs/concorrencia.md`](concorrencia.md) e as 5 consultas de [`sql/consultas_analiticas.sql`](../sql/consultas_analiticas.sql).

---

## 7. Solução Rápida de Problemas Comuns

| Sintoma / Erro | Causa Provável | Como Resolver |
|---|---|---|
| Badge vermelho **Sem conexão PostgreSQL** / `SQLSTATE 08006` | Docker Desktop fechado, container parado/reiniciado (memória `tmpfs` vazia) ou porta errada no `.env` | Abra o Docker Desktop, rode `python test/subir_banco_demo.py`, confira `APP_PGPORT=5433` e `APP_PGDATABASE=sistema_reservas_test` no `.env` e dê `F5` no navegador |
| `O site não pode ser alcançado` em `127.0.0.1:8000` | O terminal do `uvicorn` foi fechado ou interrompido com `Ctrl+C` | Rode novamente `python -m uvicorn app.main:app --reload` e mantenha o terminal aberto |
| `ERROR: [Errno 10048] error while attempting to bind on address ('127.0.0.1', 8000)` | Já existe outro terminal rodando o `uvicorn` na porta `8000` | Use o terminal que já está aberto (ou encerre o anterior) |
| Criei uma reserva nova e a tabela `mv_ocupacao_mensal` da Aba 4 ainda mostra o número anterior | Comportamento esperado de **Materialized View** (retrato físico; `app_reservas` não tem permissão de `REFRESH`) | Use o card lateral **`taxa_ocupacao(...)`** na Aba 4 para ver o valor atualizado em tempo real, ou rode `REFRESH MATERIALIZED VIEW CONCURRENTLY mv_ocupacao_mensal;` como `postgres` no pgAdmin |
