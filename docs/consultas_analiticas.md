# Documentação das 5 Consultas Analíticas

Este documento descreve o objetivo gerencial, os recursos SQL empregados e o racional técnico de cada uma das **5 consultas analíticas** implementadas em [sql/consultas_analiticas.sql](../sql/consultas_analiticas.sql), atendendo à Seção **3.4 Consultas e desempenho** do projeto.

---

## Resumo de Cobertura dos Requisitos

| # | Recurso SQL Obrigatório | Tabelas / Views Envolvidas | Objetivo Gerencial |
|---|---|---|---|
| **1** | `JOIN` múltiplo | `reserva`, `usuario`, `sala`, `sala_recurso`, `recurso` | Listar reservas futuras em laboratórios com computadores disponíveis |
| **2** | `GROUP BY` + `HAVING` | `usuario`, `reserva` | Identificar usuários com histórico volumoso e taxa de cancelamento acima de 15% |
| **3** | Subconsulta (escalar + derivada) | `sala`, `reserva` | Listar salas cuja carga horária anual supera a média geral da instituição |
| **4** | `CTE` (`WITH` encadeada) | `reserva`, `sala` | Analisar distribuição da demanda por faixa de horário e categoria de espaço |
| **5** | *Window Functions* (`RANK`, `FIRST_VALUE`, `LAG`) | `mv_ocupacao_mensal` | Gerar ranking mensal por categoria, distância para a líder e variação mês a mês |

---

## Consulta 1 — `JOIN` Múltiplo (Agenda Futura de Laboratórios com Computadores)

- **Pergunta de negócio:** *Quais reservas ativas futuras existem em laboratórios equipados com `Computador Desktop`, detalhando o usuário responsável, o código do laboratório, a quantidade de máquinas e o horário?*
- **Destaques técnicos:**
  - Encadeia 4 `INNER JOIN`s ligando as 5 principais entidades do modelo (`reserva → usuario`, `reserva → sala → sala_recurso → recurso`).
  - Converte os horários para o fuso institucional `'America/Sao_Paulo'` apenas na projeção, mantendo o filtro `r.data_inicio > NOW()` em `TIMESTAMPTZ` puro (sargável para uso de índice).

---

## Consulta 2 — `GROUP BY` + `HAVING` (Usuários com Alta Taxa de Cancelamento)

- **Pergunta de negócio:** *Quais usuários têm volume relevante de reservas (`>= 300`) e taxa de cancelamento superior a `15%`?*
- **Destaques técnicos:**
  - Utiliza a cláusula moderna do PostgreSQL `COUNT(*) FILTER (WHERE r.status = ...)` para computar reservas ativas e canceladas em uma única varredura agregada.
  - Emprega `HAVING` (e não `WHERE`) porque ambos os critérios de filtragem dependem do resultado da agregação por usuário.

---

## Consulta 3 — Subconsulta Escalar com Tabela Derivada (Salas Acima da Média Anual)

- **Pergunta de negócio:** *Quais salas acumularam, nos últimos 12 meses, um total de horas reservadas (ativas) acima da média geral de todas as salas da instituição?*
- **Destaques técnicos:**
  - A tabela derivada `sub` usa `LEFT JOIN reserva` a partir de `sala` com `COALESCE(..., 0)` para que salas ociosas entrem no denominador da média geral `AVG(sub.horas_sala)`, evitando distorção estatística.
  - A subconsulta escalar no `HAVING` compara o total de horas de cada sala contra a média institucional calculada dinamicamente.

---

## Consulta 4 — `CTE` Encadeada (Demanda por Faixa Horária e Tipo de Espaço)

- **Pergunta de negócio:** *Como as reservas se distribuem ao longo dos 7 blocos de horário (`08:00` a `20:00`) separando `SALA` e `LABORATORIO`, qual a taxa de cancelamento por faixa e qual o peso percentual de cada faixa na categoria?*
- **Destaques técnicos:**
  - Divide a lógica em duas CTEs legíveis: `base_faixas` (agregação por tipo de espaço e faixa de início em `'America/Sao_Paulo'`) e `totais_categoria` (total de reservas ativas por categoria).
  - Evita repetir a mesma subconsulta de agregação no `SELECT` principal, facilitando leitura e manutenção.

---

## Consulta 5 — *Window Functions* (`RANK`, `FIRST_VALUE` e `LAG` sobre `mv_ocupacao_mensal`)

- **Pergunta de negócio:** *Qual o ranking mensal de ocupação das salas dentro de cada categoria (`SALA` vs. `LABORATORIO`) no último trimestre fechado, qual a diferença percentual para a sala líder da categoria e qual a variação em relação ao mês anterior?*
- **Destaques técnicos:**
  - Reaproveita a materialized view `mv_ocupacao_mensal` (evitando recalcular horas ocupadas sobre toda a tabela `reserva`).
  - Calcula `LAG(taxa_ocupacao_pct) OVER (PARTITION BY id_sala ORDER BY mes)` em uma CTE **antes** do filtro do trimestre — garantindo que o primeiro mês do trimestre ainda consiga comparar com o mês imediatamente anterior.
  - Usa `RANK() OVER (PARTITION BY mes, tipo_sala ORDER BY taxa_ocupacao_pct DESC, horas_ocupadas DESC)` para ranquear salas por categoria e mês (incluindo salas com `0.00%`, como `SALA-301` no mês fechado mais recente) e `FIRST_VALUE(...)` para calcular a distância em pontos percentuais (`dif_para_lider_pp`) em relação à líder.
