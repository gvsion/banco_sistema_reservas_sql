# Decisões de Modelagem e Arquitetura — Fase 1

Documento de registro das decisões técnicas do **Sistema de Reserva de Salas e Laboratórios** (conforme cronograma do Dia 1), para manter o [01_schema.sql](../sql/01_schema.sql), o DER (`dbdiagram.io`) e as próximas etapas sincronizados entre a dupla.

---

## 1. Convenções de Nomenclatura e Tipos

- **Chaves primárias:** padrão `id_<tabela>` com `SERIAL` (`id_usuario`, `id_sala`, `id_recurso`, `id_reserva`, `id_log`) e chave composta `(id_sala, id_recurso)` em `sala_recurso`.
- **Tipos `ENUM` (4 tipos):**
  - `tipo_usuario`: `'ALUNO'`, `'PROFESSOR'`
  - `tipo_sala`: `'SALA'`, `'LABORATORIO'`
  - `status_reserva`: `'ATIVA'`, `'CANCELADA'`
  - `operacao_log`: `'CRIACAO'`, `'ALTERACAO'`, `'CANCELAMENTO'` (substituindo `VARCHAR(20)` na revisão da tabela `log_reserva`)
- **Datas e horários:** uso de `TIMESTAMPTZ` (`TIMESTAMP WITH TIME ZONE`) em `data_inicio`, `data_fim`, `data_criacao` e `data_operacao`, garantindo consistência de fuso horário e permitindo o uso de `tstzrange(...)` como expressão `IMMUTABLE`.

---

## 2. Prevenção de Sobreposição (`EXCLUDE USING gist` + `tstzrange`)

- Habilitada a extensão `btree_gist` (necessária para combinar o operador `=` em `INTEGER` com `&&` em `TSTZRANGE` no mesmo índice GiST).
- Na tabela `reserva`, foi adotada a constraint:
  ```sql
  CONSTRAINT sem_conflito
      EXCLUDE USING gist (
          id_sala WITH =,
          tstzrange(data_inicio, data_fim, '[)') WITH &&
      )
      WHERE (status = 'ATIVA')
  ```
- **Por que manter `data_inicio` e `data_fim` sem coluna extra `periodo`?**
  - Mantém compatibilidade direta com as tabelas planejadas e o DER.
  - Evita redundância de atributos na tabela `reserva` (preservando a **3FN**).
  - O intervalo semiaberto `'[)'` permite reservas consecutivas (ex.: `08:00–10:00` e `10:00–12:00`), bloqueando qualquer interseção parcial ou total.
  - O predicado `WHERE (status = 'ATIVA')` libera o horário automaticamente assim que uma reserva é cancelada.

---

## 3. Política de `ON DELETE` nas Chaves Estrangeiras

| Tabela | FK | Referência | Política | Justificativa |
|---|---|---|---|---|
| `sala_recurso` | `id_sala` | `sala(id_sala)` | `ON DELETE CASCADE` | A alocação de recursos só existe vinculada à sala; se uma sala sem reservas for removida, seus vínculos de recursos são limpos automaticamente. |
| `sala_recurso` | `id_recurso` | `recurso(id_recurso)` | `ON DELETE RESTRICT` | Evita apagar um recurso do catálogo enquanto ainda estiver alocado em alguma sala, prevenindo perda silenciosa de inventário. |
| `reserva` | `id_usuario` | `usuario(id_usuario)` | `ON DELETE RESTRICT` | Preserva o histórico de reservas e a integridade dos relatórios; usuários com histórico não devem ser excluídos fisicamente. |
| `reserva` | `id_sala` | `sala(id_sala)` | `ON DELETE RESTRICT` | Impede excluir uma sala que possua reservas ativas ou histórico passado, protegendo os relatórios de ocupação. |
| `log_reserva` | `id_reserva` | `reserva(id_reserva)` | `ON DELETE RESTRICT` | O cancelamento de reservas é lógico (`status = 'CANCELADA'`); bloquear deleção física preserva a trilha de auditoria. |

*(Obs.: caso a dupla queira ajustar alguma política na revisão conjunta, basta alterar a FK correspondente no [01_schema.sql](../sql/01_schema.sql) e atualizar esta tabela.)*

---

## 4. Alinhamento Sugerido para o Dia 2 (Contratos entre Pessoa A e Pessoa B)

Para facilitar a integração paralela entre as tarefas do Dia 2:

- **Pessoa A (funções e regra de negócio):**
  - `criar_reserva(p_id_usuario INT, p_id_sala INT, p_data_inicio TIMESTAMPTZ, p_data_fim TIMESTAMPTZ) RETURNS INT` (retorna `id_reserva`)
  - `cancelar_reserva(p_id_reserva INT, p_id_usuario INT DEFAULT NULL) RETURNS VOID` (altera `status` para `'CANCELADA'`)
  - Trigger de regra de negócio (`BEFORE INSERT OR UPDATE` em `reserva`): ex. máximo de **3 reservas ativas futuras** por usuário e/ou duração máxima (a confirmar entre a dupla).
- **Pessoa B (auditoria, cálculo e views):**
  - Trigger de auditoria (`AFTER INSERT OR UPDATE` em `reserva`): grava em `log_reserva` usando `operacao_log` (`'CRIACAO'`, `'ALTERACAO'`, `'CANCELAMENTO'`).
  - `taxa_ocupacao(p_id_sala INT, p_mes DATE) RETURNS NUMERIC`
  - Views `v_agenda_dia` e `v_reservas_usuario`.
