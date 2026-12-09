# Análise de Desempenho — 2 Índices e `EXPLAIN (ANALYZE, BUFFERS)`

Este documento apresenta a escolha técnica dos **2 índices** criados em [sql/indices.sql](../sql/indices.sql) e o comparativo de planos de execução (`EXPLAIN (ANALYZE, BUFFERS)`) **antes e depois** sobre a massa de **13.167 reservas** (Seção **3.4** do enunciado).

---

## 1. Diagnóstico Inicial (Índices Existentes Antes de `indices.sql`)

Antes da criação de [sql/indices.sql](../sql/indices.sql), a tabela `reserva` possuía apenas:
1. `reserva_pkey` (B-tree em `id_reserva`);
2. `sem_conflito` (GiST parcial em `(id_sala, tstzrange(data_inicio, data_fim, '[)')) WHERE (status = 'ATIVA')`).

No PostgreSQL, **chaves estrangeiras não recebem índices automaticamente**. Com isso, dois padrões de consulta muito frequentes no sistema sofriam **`Seq Scan` completo** sobre todas as 13.170 linhas:
- Buscar o histórico recente de um usuário (`v_reservas_usuario` filtrando por `id_usuario` + `ORDER BY data_inicio DESC`).
- Consultar a agenda de um dia específico ou próximas reservas (`v_agenda_dia` filtrando por intervalo de `data_inicio` sem restringir `id_sala`).

---

## 2. Os 2 Índices Criados ([sql/indices.sql](../sql/indices.sql))

| Índice | Definição | Benefício Principal |
|---|---|---|
| `idx_reserva_usuario_inicio` | `ON reserva (id_usuario, data_inicio DESC)` | B-tree composto que elimina o `Seq Scan` sobre todas as reservas em `v_reservas_usuario` (acessando diretamente apenas as entradas do usuário filtrado) e acelera o `COUNT(*)` de reservas futuras dentro da trigger `trg_validar_regras_reserva` (`id_usuario = ... AND data_inicio > NOW()`). |
| `idx_reserva_inicio_ativa` | `ON reserva (data_inicio) WHERE (status = 'ATIVA')` | B-tree **parcial** que atende consultas por janela temporal em `v_agenda_dia` e reservas futuras (`data_inicio > NOW()`), mantendo o índice ~15% menor ao excluir registros `'CANCELADA'`. |

> [!NOTE]
> **Por que filtramos por `data_inicio >= ... AND data_inicio < ...` (sargável) em vez de `data_reserva = ...`?**
> Na view `v_agenda_dia`, a coluna `data_reserva` é calculada por `(r.data_inicio AT TIME ZONE 'America/Sao_Paulo')::DATE`. No PostgreSQL, a função `timezone(text, timestamptz)` é marcada como `STABLE` (e não `IMMUTABLE`), logo não pode ser usada em um índice funcional sem wrappers artificiais. Filtrar por um intervalo semiaberto diretamente sobre `data_inicio` é 100% equivalente no resultado e totalmente **sargável** para o índice B-tree.

---

## 3. Consultas de Benchmark (`EXPLAIN (ANALYZE, BUFFERS)`)

### Benchmark 1 — Últimas 20 reservas de um usuário (`idx_reserva_usuario_inicio`)
```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT id_reserva, codigo_sala, data_reserva, hora_inicio, hora_fim, status
FROM v_reservas_usuario
WHERE id_usuario = (SELECT id_usuario FROM usuario WHERE matricula = 'ALU2026001')
ORDER BY data_inicio DESC
LIMIT 20;
```

- **Antes do índice:** `Seq Scan on reserva` varrendo todas as 13.170 linhas (descartando **12.723** no `Filter`) + `Sort (top-N heapsort)`.
- **Depois de `idx_reserva_usuario_inicio`:** substitui o `Seq Scan` por `Bitmap Index Scan on idx_reserva_usuario_inicio` + `Bitmap Heap Scan on reserva`, acessando diretamente apenas as **447** reservas do usuário `ALU2026001` (zero linhas descartadas por filtro) e reduzindo o tempo do scan em `reserva` em **55,3%** (`1.187 ms` → `0.530 ms`).

### Benchmark 2 — Agenda geral ativa de um dia específico (`idx_reserva_inicio_ativa`)
```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT id_reserva, codigo_sala, data_reserva, hora_inicio, hora_fim, nome_usuario
FROM v_agenda_dia
WHERE data_inicio >= ((CURRENT_DATE - 30)::TIMESTAMP AT TIME ZONE 'America/Sao_Paulo')
  AND data_inicio <  ((CURRENT_DATE - 29)::TIMESTAMP AT TIME ZONE 'America/Sao_Paulo');
```

- **Antes do índice:** `Seq Scan on reserva` varrendo todas as 13.170 linhas (descartando **13.139** no `Filter`) para retornar apenas 31 reservas ativas do dia (~0,24% de seletividade).
- **Depois de `idx_reserva_inicio_ativa`:** `Bitmap Index Scan on idx_reserva_inicio_ativa` + `Bitmap Heap Scan on reserva`, lendo apenas **5 blocos** da heap (7 páginas no total em `reserva`, contra 142 antes) e tornando a consulta **11,1× mais rápida** (`9.175 ms` → `0.826 ms`).

---

## 4. Comparativo Real Coletado (Antes vs. Depois)

- **Ambiente:** PostgreSQL **18.7** (`sistema_reservas_test`, porta `5433`, massa gerada por `seed_inicial.sql` + `seed_reservas.sql` com **13.170 reservas**, após `ANALYZE reserva;`).
- **Procedimento:** coleta do plano **Antes** sem os índices de [sql/indices.sql](../sql/indices.sql), aplicação de [sql/indices.sql](../sql/indices.sql) (com `ANALYZE reserva;`) e coleta do plano **Depois** com cache aquecido em ambos os cenários para comparação justa.

| Benchmark | Métrica | Antes (sem índice) | Depois (com índice) | Ganho |
|---|---|---|---|---|
| **1. Histórico do usuário (`v_reservas_usuario`)** | Tipo de Scan em `reserva` | `Seq Scan on reserva` | `Bitmap Index Scan` (`idx_reserva_usuario_inicio`) + `Bitmap Heap Scan` | Elimina `Seq Scan` (`12.723` → `0` linhas descartadas) |
| | Tempo no scan de `reserva` (cache aquecido) | `1.187 ms` | `0.530 ms` | **-55,3%** (2,2× mais rápido) |
| | Tempo total (`Execution Time` — cache aquecido) | `3.707 ms` | `2.839 ms` | **-23,4%** (1,3× mais rápido) |
| | Tempo total nos prints do pgAdmin 4 | `6.447 ms` | `4.813 ms` | **-25,3%** |
| | Custo estimado (`cost`) | `367.98` | `220.53` | **-40,1%** |
| | Páginas lidas (`shared hit`) | `170` (`142` em `reserva`) | `165` (`137` em `reserva`) | **-2,9%** |
| **2. Agenda de um dia (`v_agenda_dia`)** | Tipo de Scan em `reserva` | `Seq Scan on reserva` | `Bitmap Index Scan` (`idx_reserva_inicio_ativa`) + `Bitmap Heap Scan` | Elimina `Seq Scan` (`13.139` → `0` linhas descartadas) |
| | Tempo no scan de `reserva` (cache aquecido) | `8.349 ms` | `0.096 ms` | **-98,9%** (87× mais rápido) |
| | Tempo total (`Execution Time` — cache aquecido) | `9.175 ms` | `0.826 ms` | **-91,0%** (**11,1× mais rápido**) |
| | Tempo total nos prints do pgAdmin 4 | `15.736 ms` | `12.333 ms` *(scan `reserva`: `13.505 ms` → `3.859 ms`)* | **-21,6%** total (**-71,4%** no scan de `reserva`) |
| | Custo estimado (`cost`) | `675.05` | `104.30` | **-84,5%** |
| | Páginas lidas (`shared hit`) | `153` (`142` em `reserva`) | `18` (`7` em `reserva`) | **-88,2%** (**-95,1%** em `reserva`) |

> [!NOTE]
> Em ambientes containerizados (Docker + pgAdmin 4), o tempo em milissegundos sofre pequenas variações de CPU/virtualização entre execuções. Por isso, a comprovação mais robusta de ganho de desempenho está nos indicadores determinísticos do plano: **eliminação do `Seq Scan`**, queda das **linhas descartadas por filtro** (`12.723` e `13.139` → `0`), redução de **custo estimado** (`-40,1%` e `-84,5%`) e redução de **páginas lidas em `reserva`** no Benchmark 2 (`142` → `7` páginas, **-95,1%**).

---

## 5. Prints Coletados no pgAdmin 4 (Antes vs. Depois)

### Benchmark 1 — `v_reservas_usuario` (`idx_reserva_usuario_inicio`)

**Antes do índice** — `Seq Scan on reserva r`, `Rows Removed by Filter: 12723`, `Buffers: shared hit=142`, `Execution Time: 6.447 ms`:

![Benchmark 1 antes do índice no pgAdmin 4](images/b1_antes.jpeg)

**Depois do índice** — `Bitmap Index Scan on idx_reserva_usuario_inicio` (zero linhas descartadas por filtro), `Execution Time: 4.813 ms`:

![Benchmark 1 depois do índice no pgAdmin 4](images/b1_depois.jpeg)

---

### Benchmark 2 — `v_agenda_dia` (`idx_reserva_inicio_ativa`)

**Antes do índice** — `Seq Scan on reserva r` (`13.505 ms`), `Rows Removed by Filter: 13139`, `Buffers: shared hit=142`, `Execution Time: 15.736 ms`:

![Benchmark 2 antes do índice no pgAdmin 4](images/b2_antes.jpeg)

**Depois do índice** — `Bitmap Index Scan on idx_reserva_inicio_ativa` + `Bitmap Heap Scan on reserva r` (`Heap Blocks: exact=5`, `Buffers: shared hit=7` — queda de **95,1%** nas páginas lidas em `reserva`, scan reduzido de `13.505 ms` para `3.859 ms`, `Execution Time: 12.333 ms`):

![Benchmark 2 depois do índice no pgAdmin 4](images/b2_depois.png)

---

## 6. Análise Técnica dos Resultados

1. **Por que o ganho no Benchmark 2 foi tão expressivo (`11,1×` mais rápido e `-88,2%` de páginas lidas)?**
   - A consulta busca apenas **1 dia** dentro de ~13 meses (~0,24% das linhas: `31` reservas ativas em `13.170`).
   - Sem índice, o PostgreSQL foi obrigado a ler todas as `142` páginas da tabela `reserva` e descartar `13.139` linhas.
   - Com o índice parcial `idx_reserva_inicio_ativa (WHERE status = 'ATIVA')`, o otimizador acessou apenas `2` páginas do índice e `5` páginas exatas da heap (`7` páginas no total), derrubando o tempo do scan em `reserva` de `8.349 ms` para `0.096 ms`.
2. **Por que no Benchmark 1 o planejador escolheu `Bitmap Heap Scan` + `Sort` em vez de `Index Scan` sem `Sort`?**
   - Como a view `v_reservas_usuario` possui `ORDER BY r.data_inicio DESC` internamente, o PostgreSQL encapsula o resultado da view em um `Subquery Scan` antes de aplicar o `LIMIT 20` externo. Além disso, as `447` reservas do usuário `ALU2026001` foram geradas aleatoriamente ao longo de 13 meses e estão espalhadas em `134` das `142` páginas da tabela.
   - Diante disso, o otimizador avaliou corretamente que fazer `Bitmap Index Scan` em `idx_reserva_usuario_inicio` (filtrando apenas as `447` linhas do usuário em `0.066 ms`) seguido de `Bitmap Heap Scan` ordenado por bloco físico é mais eficiente que `447` leituras aleatórias na heap — ainda assim eliminando o `Seq Scan` e reduzindo o custo estimado em **40,1%** e o tempo do scan em `reserva` em **55,3%**.
   - Adicionalmente, o índice composto `(id_usuario, data_inicio DESC)` continua atendendo em `O(log N)` a verificação de limite futuro na trigger `trg_validar_regras_reserva` (`WHERE id_usuario = ... AND status = 'ATIVA' AND data_inicio > NOW()`).

---

## 7. Saídas Completas do `EXPLAIN (ANALYZE, BUFFERS)` (Referência Textual)

#### Benchmark 1 — ANTES (`Seq Scan on reserva`)
```text
Limit  (cost=367.73..367.98 rows=20 width=142) (actual time=3.244..3.349 rows=20.00 loops=1)
  Buffers: shared hit=170
  InitPlan 1
    ->  Index Scan using usuario_matricula_key on usuario  (cost=0.14..8.16 rows=1 width=4) (actual time=0.065..0.067 rows=1.00 loops=1)
          Index Cond: ((matricula)::text = 'ALU2026001'::text)
          Index Searches: 1
          Buffers: shared hit=2
  ->  Subquery Scan on v_reservas_usuario  (cost=359.57..365.06 rows=439 width=142) (actual time=3.241..3.341 rows=20.00 loops=1)
        Buffers: shared hit=170
        ->  Sort  (cost=359.57..360.67 rows=439 width=772) (actual time=3.237..3.242 rows=20.00 loops=1)
              Sort Key: r.data_inicio DESC
              Sort Method: top-N heapsort  Memory: 30kB
              Buffers: shared hit=170
              ->  Nested Loop  (cost=0.30..340.30 rows=439 width=772) (actual time=0.254..2.931 rows=447.00 loops=1)
                    Buffers: shared hit=170
                    ->  Nested Loop  (cost=0.14..319.17 rows=439 width=28) (actual time=0.159..1.380 rows=447.00 loops=1)
                          Buffers: shared hit=146
                          ->  Index Only Scan using usuario_pkey on usuario u  (cost=0.14..8.16 rows=1 width=4) (actual time=0.116..0.120 rows=1.00 loops=1)
                                Index Cond: (id_usuario = (InitPlan 1).col1)
                                Heap Fetches: 1
                                Index Searches: 1
                                Buffers: shared hit=4
                          ->  Seq Scan on reserva r  (cost=0.00..306.62 rows=439 width=32) (actual time=0.041..1.187 rows=447.00 loops=1)
                                Filter: (id_usuario = (InitPlan 1).col1)
                                Rows Removed by Filter: 12723
                                Buffers: shared hit=142
                    ->  Memoize  (cost=0.16..0.29 rows=1 width=62) (actual time=0.000..0.000 rows=1.00 loops=447)
                          Cache Key: r.id_sala
                          Cache Mode: logical
                          Hits: 435  Misses: 12  Evictions: 0  Overflows: 0  Memory Usage: 2kB
                          Buffers: shared hit=24
                          ->  Index Scan using sala_pkey on sala s  (cost=0.15..0.28 rows=1 width=62) (actual time=0.006..0.006 rows=1.00 loops=12)
                                Index Cond: (id_sala = r.id_sala)
                                Index Searches: 12
                                Buffers: shared hit=24
Planning Time: 0.681 ms
Execution Time: 3.707 ms
```

#### Benchmark 1 — DEPOIS (`Bitmap Index Scan on idx_reserva_usuario_inicio`)
```text
Limit  (cost=220.28..220.53 rows=20 width=142) (actual time=2.480..2.490 rows=20.00 loops=1)
  Buffers: shared hit=165
  InitPlan 1
    ->  Index Scan using usuario_matricula_key on usuario  (cost=0.14..8.16 rows=1 width=4) (actual time=0.053..0.055 rows=1.00 loops=1)
          Index Cond: ((matricula)::text = 'ALU2026001'::text)
          Index Searches: 1
          Buffers: shared hit=2
  ->  Subquery Scan on v_reservas_usuario  (cost=212.12..217.61 rows=439 width=142) (actual time=2.478..2.485 rows=20.00 loops=1)
        Buffers: shared hit=165
        ->  Sort  (cost=212.12..213.22 rows=439 width=772) (actual time=2.475..2.478 rows=20.00 loops=1)
              Sort Key: r.data_inicio DESC
              Sort Method: top-N heapsort  Memory: 30kB
              Buffers: shared hit=165
              ->  Nested Loop  (cost=11.99..192.85 rows=439 width=772) (actual time=0.373..2.239 rows=447.00 loops=1)
                    Buffers: shared hit=165
                    ->  Nested Loop  (cost=11.83..171.72 rows=439 width=28) (actual time=0.288..0.709 rows=447.00 loops=1)
                          Buffers: shared hit=141
                          ->  Index Only Scan using usuario_pkey on usuario u  (cost=0.14..8.16 rows=1 width=4) (actual time=0.096..0.099 rows=1.00 loops=1)
                                Index Cond: (id_usuario = (InitPlan 1).col1)
                                Heap Fetches: 1
                                Index Searches: 1
                                Buffers: shared hit=4
                          ->  Bitmap Heap Scan on reserva r  (cost=11.69..159.17 rows=439 width=32) (actual time=0.188..0.530 rows=447.00 loops=1)
                                Recheck Cond: (id_usuario = (InitPlan 1).col1)
                                Heap Blocks: exact=134
                                Buffers: shared hit=137
                                ->  Bitmap Index Scan on idx_reserva_usuario_inicio  (cost=0.00..11.58 rows=439 width=0) (actual time=0.066..0.066 rows=447.00 loops=1)
                                      Index Cond: (id_usuario = (InitPlan 1).col1)
                                      Index Searches: 1
                                      Buffers: shared hit=3
                    ->  Memoize  (cost=0.16..0.29 rows=1 width=62) (actual time=0.000..0.000 rows=1.00 loops=447)
                          Cache Key: r.id_sala
                          Cache Mode: logical
                          Hits: 435  Misses: 12  Evictions: 0  Overflows: 0  Memory Usage: 2kB
                          Buffers: shared hit=24
                          ->  Index Scan using sala_pkey on sala s  (cost=0.15..0.28 rows=1 width=62) (actual time=0.005..0.005 rows=1.00 loops=12)
                                Index Cond: (id_sala = r.id_sala)
                                Index Searches: 12
                                Buffers: shared hit=24
Planning Time: 0.600 ms
Execution Time: 2.839 ms
```

#### Benchmark 2 — ANTES (`Seq Scan on reserva`)
```text
Subquery Scan on v_agenda_dia  (cost=674.77..675.05 rows=22 width=348) (actual time=8.937..8.951 rows=31.00 loops=1)
  Buffers: shared hit=153
  ->  Sort  (cost=674.77..674.83 rows=22 width=388) (actual time=8.933..8.938 rows=31.00 loops=1)
        Sort Key: (((r.data_inicio AT TIME ZONE 'America/Sao_Paulo'::text))::date), s.codigo, r.data_inicio
        Sort Method: quicksort  Memory: 27kB
        Buffers: shared hit=153
        ->  Hash Join  (cost=12.86..674.28 rows=22 width=388) (actual time=0.845..8.822 rows=31.00 loops=1)
              Hash Cond: (r.id_usuario = u.id_usuario)
              Buffers: shared hit=153
              ->  Nested Loop  (cost=0.16..661.19 rows=22 width=82) (actual time=0.759..8.575 rows=31.00 loops=1)
                    Buffers: shared hit=152
                    ->  Seq Scan on reserva r  (cost=0.00..635.88 rows=22 width=28) (actual time=0.686..8.349 rows=31.00 loops=1)
                          Filter: ((status = 'ATIVA'::status_reserva) AND (data_inicio >= (((CURRENT_DATE - 30))::timestamp without time zone AT TIME ZONE 'America/Sao_Paulo'::text)) AND (data_inicio < (((CURRENT_DATE - 29))::timestamp without time zone AT TIME ZONE 'America/Sao_Paulo'::text)))
                          Rows Removed by Filter: 13139
                          Buffers: shared hit=142
                    ->  Memoize  (cost=0.16..2.36 rows=1 width=62) (actual time=0.006..0.006 rows=1.00 loops=31)
                          Cache Key: r.id_sala
                          Cache Mode: logical
                          Hits: 26  Misses: 5  Evictions: 0  Overflows: 0  Memory Usage: 1kB
                          Buffers: shared hit=10
                          ->  Index Scan using sala_pkey on sala s  (cost=0.15..2.35 rows=1 width=62) (actual time=0.026..0.026 rows=1.00 loops=5)
                                Index Cond: (id_sala = r.id_sala)
                                Index Searches: 5
                                Buffers: shared hit=10
              ->  Hash  (cost=11.20..11.20 rows=120 width=222) (actual time=0.045..0.046 rows=30.00 loops=1)
                    Buckets: 1024  Batches: 1  Memory Usage: 10kB
                    Buffers: shared hit=1
                    ->  Seq Scan on usuario u  (cost=0.00..11.20 rows=120 width=222) (actual time=0.013..0.017 rows=30.00 loops=1)
                          Buffers: shared hit=1
Planning Time: 0.566 ms
Execution Time: 9.175 ms
```

#### Benchmark 2 — DEPOIS (`Bitmap Index Scan on idx_reserva_inicio_ativa`)
```text
Subquery Scan on v_agenda_dia  (cost=104.03..104.30 rows=22 width=348) (actual time=0.384..0.394 rows=31.00 loops=1)
  Buffers: shared hit=18
  ->  Sort  (cost=104.03..104.08 rows=22 width=388) (actual time=0.382..0.386 rows=31.00 loops=1)
        Sort Key: (((r.data_inicio AT TIME ZONE 'America/Sao_Paulo'::text))::date), s.codigo, r.data_inicio
        Sort Method: quicksort  Memory: 27kB
        Buffers: shared hit=18
        ->  Hash Join  (cost=17.39..103.54 rows=22 width=388) (actual time=0.193..0.306 rows=31.00 loops=1)
              Hash Cond: (r.id_usuario = u.id_usuario)
              Buffers: shared hit=18
              ->  Nested Loop  (cost=4.69..90.45 rows=22 width=82) (actual time=0.121..0.159 rows=31.00 loops=1)
                    Buffers: shared hit=17
                    ->  Bitmap Heap Scan on reserva r  (cost=4.53..65.13 rows=22 width=28) (actual time=0.082..0.096 rows=31.00 loops=1)
                          Recheck Cond: ((data_inicio >= (((CURRENT_DATE - 30))::timestamp without time zone AT TIME ZONE 'America/Sao_Paulo'::text)) AND (data_inicio < (((CURRENT_DATE - 29))::timestamp without time zone AT TIME ZONE 'America/Sao_Paulo'::text)) AND (status = 'ATIVA'::status_reserva))
                          Heap Blocks: exact=5
                          Buffers: shared hit=7
                          ->  Bitmap Index Scan on idx_reserva_inicio_ativa  (cost=0.00..4.52 rows=22 width=0) (actual time=0.064..0.064 rows=31.00 loops=1)
                                Index Cond: ((data_inicio >= (((CURRENT_DATE - 30))::timestamp without time zone AT TIME ZONE 'America/Sao_Paulo'::text)) AND (data_inicio < (((CURRENT_DATE - 29))::timestamp without time zone AT TIME ZONE 'America/Sao_Paulo'::text)))
                                Index Searches: 1
                                Buffers: shared hit=2
                    ->  Memoize  (cost=0.16..2.36 rows=1 width=62) (actual time=0.001..0.001 rows=1.00 loops=31)
                          Cache Key: r.id_sala
                          Cache Mode: logical
                          Hits: 26  Misses: 5  Evictions: 0  Overflows: 0  Memory Usage: 1kB
                          Buffers: shared hit=10
                          ->  Index Scan using sala_pkey on sala s  (cost=0.15..2.35 rows=1 width=62) (actual time=0.006..0.006 rows=1.00 loops=5)
                                Index Cond: (id_sala = r.id_sala)
                                Index Searches: 5
                                Buffers: shared hit=10
              ->  Hash  (cost=11.20..11.20 rows=120 width=222) (actual time=0.033..0.034 rows=30.00 loops=1)
                    Buckets: 1024  Batches: 1  Memory Usage: 10kB
                    Buffers: shared hit=1
                    ->  Seq Scan on usuario u  (cost=0.00..11.20 rows=120 width=222) (actual time=0.012..0.015 rows=30.00 loops=1)
                          Buffers: shared hit=1
Planning Time: 0.594 ms
Execution Time: 0.826 ms
```
