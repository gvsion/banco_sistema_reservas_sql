# Sistema de Reserva de Salas e Laboratórios

Projeto de banco de dados em **PostgreSQL** para gerenciamento de reservas de salas e laboratórios de uma instituição. A arquitetura segue o princípio de **banco como núcleo**: todas as regras de negócio, validações de conflito, auditoria e controle de acesso ficam no PostgreSQL (*constraints*, *triggers*, *functions*, *views* e *roles*), mantendo a aplicação apenas como uma "casca" sem uso de ORM.

> **Status:** Em desenvolvimento (Fase de modelagem e integridade declarativa concluída; programação no banco, consultas, segurança e aplicação em andamento).

---

## Checklist do Projeto

### Modelagem e Integridade Declarativa
- [x] Definição do esquema relacional com 6 tabelas (`usuario`, `sala`, `recurso`, `sala_recurso`, `reserva`, `log_reserva`) — [`sql/01_schema.sql`](sql/01_schema.sql)
- [x] Tipos `ENUM` (`tipo_usuario`, `tipo_sala`, `status_reserva`, `operacao_log`), `CHECK`, `UNIQUE`, `NOT NULL` e `FK`s com `ON DELETE` justificado
- [x] Prevenção de sobreposição de horários na mesma sala com `EXCLUDE USING gist` e `tstzrange` (`btree_gist`)
- [x] Justificativa de conformidade com a Terceira Forma Normal (3FN) — [`docs/normalizacao_3fn.md`](docs/normalizacao_3fn.md)
- [x] Registro de decisões técnicas de modelagem — [`docs/decisoes.md`](docs/decisoes.md)

### Programação no Banco
- [ ] Trigger de auditoria gravando inserções, alterações e cancelamentos em `log_reserva`
- [ ] Trigger de regra de negócio (ex.: limite de reservas ativas futuras por usuário ou duração máxima)
- [ ] Function/Procedure `criar_reserva(...)` com validação e inserção transacional
- [ ] Function/Procedure de cancelamento de reserva e `taxa_ocupacao(sala, mes)`
- [ ] Tratamento de erros com `RAISE EXCEPTION` e mensagens claras

### Consultas, Massa de Dados e Desempenho
- [ ] Views `v_agenda_dia` e `v_reservas_usuario`
- [ ] Materialized View de ocupação mensal
- [ ] 5 consultas analíticas documentadas (`JOIN`, `GROUP BY`/`HAVING`, subconsulta, CTE e *window function*)
- [ ] Seed inicial (salas, usuários e recursos) + população de >= 10.000 reservas via `generate_series`/`random()`
- [ ] Criação de 2 índices com comparativo de `EXPLAIN ANALYZE` (antes e depois)

### Transações, Concorrência e Segurança
- [ ] Roteiro e resultado da demonstração de concorrência com duas sessões simultâneas
- [ ] Criação da role `app_reservas` com permissão restrita a `EXECUTE` nas functions e `SELECT` nas views (sem acesso direto às tabelas)

### Aplicação (Casca sem ORM)
- [ ] Listar agenda de uma sala em um dia (consulta à view)
- [ ] Criar reserva (chamada à function/procedure)
- [ ] Cancelar reserva (chamada à function/procedure)
- [ ] Exibir relatório de ocupação por sala no mês (consulta à view / materialized view)

---

## Diagrama Entidade-Relacionamento (DER)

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
        timestamp data_inicio "NOT NULL"
        timestamp data_fim "NOT NULL, CHECK (data_fim > data_inicio)"
        status_reserva status "NOT NULL, DEFAULT ATIVA (ATIVA | CANCELADA)"
        timestamp data_criacao "NOT NULL, DEFAULT CURRENT_TIMESTAMP"
    }

    log_reserva {
        serial id_log PK
        integer id_reserva FK "NOT NULL"
        operacao_log operacao "NOT NULL (CRIACAO | ALTERACAO | CANCELAMENTO)"
        text descricao
        timestamp data_operacao "NOT NULL, DEFAULT CURRENT_TIMESTAMP"
    }
```

---

## Estrutura do Repositório

```text
.
├── app/                         # Aplicação cliente (a implementar, sem ORM)
├── docs/
│   ├── decisoes.md              # Decisões técnicas de modelagem e arquitetura
│   └── normalizacao_3fn.md      # Comprovação de conformidade com a 3FN
├── sql/
│   └── 01_schema.sql            # DDL: extensão btree_gist, ENUMs, tabelas e constraints
└── README.md
```

---

## Destaques da Modelagem Atual

- **Prevenção de conflitos no banco (`sem_conflito`):** utiliza a extensão `btree_gist` e `EXCLUDE USING gist (id_sala WITH =, tstzrange(data_inicio, data_fim, '[)') WITH &&) WHERE (status = 'ATIVA')`. O intervalo semiaberto `[)` permite reservas consecutivas (ex.: `08:00–10:00` e `10:00–12:00`), enquanto reservas canceladas liberam o horário automaticamente.
- **Integridade referencial:** `ON DELETE CASCADE` apenas em `sala_recurso(id_sala)` e `ON DELETE RESTRICT` nas demais chaves estrangeiras para preservar histórico de reservas, inventário de recursos e trilha de auditoria em `log_reserva`. Mais detalhes em [`docs/decisoes.md`](docs/decisoes.md).
- **Normalização (3FN):** todas as tabelas estão normalizadas na Terceira Forma Normal, sem atributos multivalorados, dependências parciais ou transitivas. Detalhamento completo em [`docs/normalizacao_3fn.md`](docs/normalizacao_3fn.md).
