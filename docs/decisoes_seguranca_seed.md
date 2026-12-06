# Decisões Técnicas de Massa de Dados (Seed) e Segurança (`app_reservas`)

Este documento registra e justifica as escolhas adotadas nos scripts [sql/seed_inicial.sql](../sql/seed_inicial.sql), [sql/seed_reservas.sql](../sql/seed_reservas.sql) e [sql/roles.sql](../sql/roles.sql), atendendo aos requisitos de carga volumosa (Seção **3.4**) e segurança por papéis (Seção **3.5**) do projeto.

---

## 1. Estratégia de Separação do Seed (`seed_inicial.sql` vs. `seed_reservas.sql`)

Mantivemos o padrão modular adotado em `sql/`:
- **[sql/seed_inicial.sql](../sql/seed_inicial.sql):** popula apenas o catálogo institucional (**12 salas/laboratórios**, **8 recursos**, alocações N:N em `sala_recurso` e **30 usuários** entre alunos e professores). Usa `ON CONFLICT DO NOTHING` e `JOIN` por `codigo`/`nome` para não depender de IDs fixos de sequência.
- **[sql/seed_reservas.sql](../sql/seed_reservas.sql):** gera a massa de **`>= 10.000` reservas** (`generate_series` + `random()`), cancelamentos lógicos históricos, reservas futuras de demonstração e atualização da `mv_ocupacao_mensal`.

---

## 2. Como gerar >= 10.000 reservas respeitando todas as triggers e constraints (sem `DISABLE TRIGGER`)

Um erro comum em cargas sintéticas é desabilitar triggers (`ALTER TABLE ... DISABLE TRIGGER ALL`) ou gerar timestamps totalmente aleatórios, o que provoca conflitos de sobreposição na constraint GiST `sem_conflito` ou violações das regras de negócio. Nossa estratégia evita ambos os problemas:

1. **Grade cartesiana livre de colisões (`sala × dia × bloco de 2h`):**
   - Usamos `generate_series` para combinar as 12 salas, ~390 dias passados (`CURRENT_DATE - 395` até `CURRENT_DATE - 6`) e os 7 blocos pares do expediente (`generate_series(8, 20, 2)` → `08h–10h`, `10h–12h`, ..., `20h–22h`) no fuso `'America/Sao_Paulo'`.
   - Como cada par `(id_sala, dia, hora_inicio)` é único e consecutivo (`[08,10)`, `[10,12)`, ...), **nenhuma sobreposição ocorre** na constraint `sem_conflito` e **100% das linhas passam pela trigger `trg_validar_regras_reserva`**.
2. **Datas históricas para a massa volumosa + amostra futura via `criar_reserva`:**
   - A trigger `trg_validar_regras_reserva` limita apenas reservas **ativas futuras** (`data_inicio > NOW()`), enquanto o bloqueio de datas no passado fica na function `criar_reserva`. Assim, o `INSERT` histórico carrega ~12.500–13.500 reservas nos últimos 13 meses de forma limpa, e um bloco `DO $$` ao final cria ~14 reservas **futuras** chamando diretamente `criar_reserva(...)` para abastecer `v_agenda_dia` e os testes de aplicação/concorrência.
3. **Cancelamentos reais para trilha de auditoria:**
   - Em vez de inserir linhas já nascendo como `'CANCELADA'` (o que deixaria `log_reserva` apenas com `'CRIACAO'`), inserimos as reservas como `'ATIVA'` e executamos um `UPDATE reserva SET status = 'CANCELADA'` em ~15% da massa histórica. Isso aciona `trg_auditoria_reserva` e povoa `log_reserva` com eventos legítimos de **`CRIACAO`** e **`CANCELAMENTO`**.
4. **Distribuição heterogênea e sala ociosa intencional:**
   - Laboratórios de uso intensivo (`LAB-01`, `LAB-02`) têm probabilidade maior que salas comuns, dias úteis têm peso `4×` maior que fins de semana, e `SALA-301` fica deliberadamente com **0 reservas no mês fechado mais recente** — garantindo métricas ricas para as consultas analíticas (`GROUP BY/HAVING`, `RANK() OVER`) e demonstrando o comportamento de `0.00%` da `mv_ocupacao_mensal`.
5. **Reprodutibilidade (`setseed`) e `REFRESH MATERIALIZED VIEW`:**
   - `SELECT setseed(0.42);` garante a mesma distribuição sempre que o banco for recriado do zero.
   - Ao término do commit, `REFRESH MATERIALIZED VIEW mv_ocupacao_mensal;` sincroniza a view materializada com a massa recém-carregada (em produção, atualizações posteriores podem usar `REFRESH MATERIALIZED VIEW CONCURRENTLY mv_ocupacao_mensal;`).

---

## 3. Modelo de Segurança da Role `app_reservas` ([sql/roles.sql](../sql/roles.sql))

A arquitetura de **banco como núcleo** exige que a aplicação nunca leia ou altere diretamente as tabelas base (`usuario`, `sala`, `recurso`, `sala_recurso`, `reserva`, `log_reserva`), interagindo apenas pela interface pública do banco.

| Princípio aplicado | Implementação em `sql/roles.sql` | Por que é necessário? |
|---|---|---|
| **Criação idempotente e banco dinâmico** | Bloco `DO $$` checando `pg_roles` + `EXECUTE format('GRANT CONNECT ON DATABASE %I ...', current_database())` | Permite reexecutar o script sem erro e funciona independente do nome escolhido para o database local. |
| **Revogação explícita de `PUBLIC`** | `REVOKE CREATE ON SCHEMA public`, `REVOKE ALL ON ALL TABLES/SEQUENCES` e `REVOKE ALL ON FUNCTION ... FROM PUBLIC` | No PostgreSQL, funções novas concedem `EXECUTE` para `PUBLIC` por padrão. Revogar de `PUBLIC` impede que `app_reservas` herde permissão em funções internas de trigger (`fn_validar_regras_reserva`, `fn_auditoria_reserva`). |
| **Interface estrita de leitura (`SELECT`)** | `GRANT SELECT ON v_agenda_dia, v_reservas_usuario, mv_ocupacao_mensal TO app_reservas;` | As views padrão rodam com os privilégios do seu proprietário (`security_invoker = false`), e a materialized view possui armazenamento próprio. Assim `app_reservas` lê as 3 views sem ter `SELECT` nas tabelas base. |
| **Interface estrita de escrita/cálculo (`EXECUTE`)** | `GRANT EXECUTE` apenas em `criar_reserva`, `cancelar_reserva` e `taxa_ocupacao` | Como essas 3 functions são `SECURITY DEFINER SET search_path = public, pg_temp`, elas executam as operações internas com os privilégios do dono do esquema sem expor acesso direto a `reserva` ou `log_reserva`. |

> [!NOTE]
> **Nota sobre `REFRESH MATERIALIZED VIEW`:** apenas o proprietário da `mv_ocupacao_mensal` (ou superusuário) pode atualizá-la diretamente. `app_reservas` possui estritamente `SELECT` (leitura), mantendo a separação entre operação da aplicação e rotinas administrativas de atualização do relatório mensal.
