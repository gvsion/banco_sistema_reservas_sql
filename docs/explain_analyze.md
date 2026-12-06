# Análise de Desempenho — 2 Índices e `EXPLAIN (ANALYZE, BUFFERS)`

Este documento apresenta a escolha técnica dos **2 índices** criados em [sql/indices.sql](../sql/indices.sql) e o comparativo de planos de execução (`EXPLAIN (ANALYZE, BUFFERS)`) **antes e depois** sobre a massa de **13.167 reservas** (Seção **3.4** do enunciado).

---

## 1. Diagnóstico Inicial (Índices Existentes Antes de `indices.sql`)

Antes da criação de [sql/indices.sql](../sql/indices.sql), a tabela `reserva` possuía apenas:
1. `reserva_pkey` (B-tree em `id_reserva`);
2. `sem_conflito` (GiST parcial em `(id_sala, tstzrange(data_inicio, data_fim, '[)')) WHERE (status = 'ATIVA')`).

No PostgreSQL, **chaves estrangeiras não recebem índices automaticamente**. Com isso, dois padrões de consulta muito frequentes no sistema sofriam **`Seq Scan` completo** sobre todas as 13.167 linhas:
- Buscar o histórico recente de um usuário (`v_reservas_usuario` filtrando por `id_usuario` + `ORDER BY data_inicio DESC`).
- Consultar a agenda de um dia específico ou próximas reservas (`v_agenda_dia` filtrando por intervalo de `data_inicio` sem restringir `id_sala`).

---

## 2. Os 2 Índices Criados ([sql/indices.sql](../sql/indices.sql))

| Índice | Definição | Benefício Principal |
|---|---|---|
| `idx_reserva_usuario_inicio` | `ON reserva (id_usuario, data_inicio DESC)` | B-tree composto que atende diretamente ao filtro por usuário **e já entrega as linhas na ordem `DESC`**, eliminando tanto o `Seq Scan` quanto o nó de `Sort` em `v_reservas_usuario` — além de acelerar o `COUNT(*)` futuro dentro de `trg_validar_regras_reserva`. |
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

- **Antes do índice (esperado):** `Seq Scan on reserva` lendo todas as 13.167 linhas (descartando ~12.730 no `Filter`) + `Sort (top-N heapsort)`.
- **Depois de `idx_reserva_usuario_inicio` (esperado):** `Index Scan using idx_reserva_usuario_inicio on reserva` sem nó de `Sort`, parando imediatamente após ler as primeiras 20 entradas do índice.

### Benchmark 2 — Agenda geral ativa de um dia específico (`idx_reserva_inicio_ativa`)
```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT id_reserva, codigo_sala, data_reserva, hora_inicio, hora_fim, nome_usuario
FROM v_agenda_dia
WHERE data_inicio >= ((CURRENT_DATE - 30)::TIMESTAMP AT TIME ZONE 'America/Sao_Paulo')
  AND data_inicio <  ((CURRENT_DATE - 29)::TIMESTAMP AT TIME ZONE 'America/Sao_Paulo');
```

- **Antes do índice (esperado):** `Seq Scan on reserva` varrendo todas as 13.167 linhas para retornar ~30–45 reservas do dia (~0,3% de seletividade).
- **Depois de `idx_reserva_inicio_ativa` (esperado):** `Index Scan` / `Bitmap Index Scan using idx_reserva_inicio_ativa on reserva`, acessando apenas as poucas páginas correspondentes ao dia consultado.

---

## 4. Comparativo Real Coletado no pgAdmin (Antes vs. Depois)

> *Executar `ANALYZE reserva;` antes de coletar o "Antes", aplicar [sql/indices.sql](../sql/indices.sql) e coletar o "Depois" — preencher abaixo com os números e prints reais da execução:*

| Benchmark | Métrica | Antes (sem índice) | Depois (com índice) | Ganho |
|---|---|---|---|---|
| **1. Histórico do usuário (`v_reservas_usuario`)** | Tipo de Scan | *(pendente)* | *(pendente)* | — |
| | Tempo de execução (`Execution Time`) | *(pendente)* | *(pendente)* | — |
| | Páginas lidas (`shared hit/read`) | *(pendente)* | *(pendente)* | — |
| **2. Agenda de um dia (`v_agenda_dia`)** | Tipo de Scan | *(pendente)* | *(pendente)* | — |
| | Tempo de execução (`Execution Time`) | *(pendente)* | *(pendente)* | — |
| | Páginas lidas (`shared hit/read`) | *(pendente)* | *(pendente)* | — |

### Saídas Completas do `EXPLAIN (ANALYZE, BUFFERS)`
*(Colar aqui os planos completos "Antes" e "Depois" gerados no pgAdmin.)*
