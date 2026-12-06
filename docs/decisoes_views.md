# Decisões Técnicas de Views e Materialized View

Este documento explica e justifica as escolhas adotadas em [sql/views_reserva.sql](../sql/views_reserva.sql) para atender à seção **3.4 Consultas e desempenho** e às funcionalidades **1** e **4** da aplicação (seção **2**) do enunciado do projeto.

---

## 1. Por que usar `VIEW` comum vs. `MATERIALIZED VIEW`?

| Objeto | Tipo | Justificativa Técnica |
|---|---|---|
| `v_agenda_dia` | `VIEW` | A consulta de agenda de uma sala em um dia exige **leitura em tempo real**. Se um usuário acabou de criar ou cancelar uma reserva, a próxima leitura da agenda deve refletir a mudança imediatamente, sem atraso de cache. |
| `v_reservas_usuario` | `VIEW` | O painel/listagem de reservas de um usuário também exige **consistência imediata** (inclusive para exibir `id_reserva` e `status` atualizados antes e depois de `cancelar_reserva`). |
| `mv_ocupacao_mensal` | `MATERIALIZED VIEW` | O relatório mensal agrega **todas as reservas ativas** cruzando salas e meses (`COUNT`, `SUM` de horas e cálculo percentual). Com `>= 10.000` reservas no banco, persistir o resultado pré-computado em disco evita recalcular agregações pesadas a cada abertura do relatório gerencial. |

---

## 2. Escopo de Status em `v_agenda_dia` vs. `v_reservas_usuario`

- **`v_agenda_dia` filtra apenas `WHERE r.status = 'ATIVA'`:** o objetivo funcional da agenda diária da sala é mostrar quais blocos de horário estão efetivamente ocupados naquele dia. Reservas canceladas liberam o horário (em consonância com `WHERE (status = 'ATIVA')` da constraint `sem_conflito`) e não devem poluir a grade disponível da sala.
- **`v_reservas_usuario` retorna todos os status (`ATIVA` e `CANCELADA`):** do ponto de vista do usuário, é útil consultar tanto suas reservas ativas (que podem ser filtradas na aplicação com `WHERE status = 'ATIVA'` para cancelamento) quanto seu histórico completo de agendamentos passados e cancelados.
- **Padronização de fuso horário (`America/Sao_Paulo`):** ambas as views expõem `data_reserva`, `hora_inicio` e `hora_fim` já convertidos para o fuso institucional, facilitando filtros simples na aplicação (ex.: `WHERE codigo_sala = $1 AND data_reserva = $2`) sem depender da configuração de `TimeZone` do cliente.

---

## 3. Desenho de `mv_ocupacao_mensal`: Visibilidade de Salas Ociosas (`0.00%`) e Consistência

1. **Por que usar `CROSS JOIN` entre `sala` e os meses + `LEFT JOIN reserva`?**
   - Se a view materializada fizesse um `INNER JOIN` direto a partir de `reserva`, qualquer sala ou laboratório que tivesse **zero reservas** em determinado mês desapareceria do relatório mensal.
   - Com a CTE `grade_sala_mes` (`sala CROSS JOIN meses`) seguida de `LEFT JOIN reserva` e cláusula `FILTER (WHERE r.id_reserva IS NOT NULL)` na agregação (necessária porque `LEAST`/`GREATEST` no PostgreSQL ignoram `NULL` quando não há linha correspondente no `LEFT JOIN`), todas as salas cadastradas aparecem em todos os meses apurados — exibindo `total_reservas = 0`, `horas_ocupadas = 0.00` e `taxa_ocupacao_pct = 0.00` para salas ociosas.
2. **Simetria matemática com `taxa_ocupacao(id_sala, mes)`:**
   - Tanto a função escalar `taxa_ocupacao` ([sql/functions.sql](../sql/functions.sql)) quanto `mv_ocupacao_mensal` adotam exatamente a mesma base de **`14 horas/dia`** (`dias_mes * 14`, correspondente ao expediente `08:00–22:00`), o mesmo filtro `tstzrange(...) && tstzrange(...)` e o mesmo recorte defensivo com `GREATEST`/`LEAST`. Assim, ambos os caminhos produzem sempre **o mesmo percentual até a segunda casa decimal**.

---

## 4. Atualização Sem Bloqueio (`UNIQUE INDEX` + `REFRESH CONCURRENTLY`)

Como uma `MATERIALIZED VIEW` armazena um retrato físico em disco, seus dados são atualizados sob demanda via comando `REFRESH MATERIALIZED VIEW`:

- Um `REFRESH MATERIALIZED VIEW mv_ocupacao_mensal;` simples adquire um lock exclusivo (`ACCESS EXCLUSIVE`), bloqueando consultas `SELECT` na view enquanto o recálculo ocorre.
- Para permitir atualização **sem travar leituras simultâneas da aplicação**, criamos o índice único:
  ```sql
  CREATE UNIQUE INDEX idx_mv_ocupacao_mensal_sala_mes
      ON mv_ocupacao_mensal (id_sala, mes);
  ```
- No PostgreSQL, a presença de um `UNIQUE INDEX` sem cláusula `WHERE` sobre uma chave única da view materializada (`(id_sala, mes)`) habilita o comando:
  ```sql
  REFRESH MATERIALIZED VIEW CONCURRENTLY mv_ocupacao_mensal;
  ```

---

## 5. Integração com Segurança e Role `app_reservas` (Seção 3.5)

No PostgreSQL, views criadas sem `security_invoker = true` verificam permissões nas tabelas base usando o **proprietário da view** (dono do esquema), e uma `MATERIALIZED VIEW` possui armazenamento físico próprio.

Isso significa que, na Seção 3.5, bastará conceder:
```sql
GRANT SELECT ON v_agenda_dia, v_reservas_usuario, mv_ocupacao_mensal TO app_reservas;
```
para que a aplicação consulte a agenda diária, as reservas por usuário e o relatório mensal de ocupação **sem possuir permissão de `SELECT` direto nas tabelas `usuario`, `sala` ou `reserva`**.
