# Sistema de Reserva de Salas e Laboratórios

Projeto acadêmico de banco de dados: uma aplicação simples (CLI ou web mínima) para reservar salas e laboratórios. A aplicação é apenas uma casca — **toda a regra de negócio importante fica no PostgreSQL** (constraints, triggers, functions, views e permissões).

| | |
|---|---|
| **Duração** | 10 dias |
| **Equipe** | 2 alunos |
| **SGBD** | PostgreSQL |
| **App** | Linguagem livre (Python + psycopg, Node + pg, Java + JDBC, etc.) |
| **Restrição** | Sem ORM que esconda o SQL |

---

## Funcionalidades da aplicação (apenas 4)

1. **Listar a agenda** de uma sala em um dia → consulta a uma view  
2. **Criar reserva** → chama function/procedure do banco  
3. **Cancelar reserva** → chama function/procedure do banco  
4. **Relatório de ocupação** por sala no mês → view ou materialized view  

A aplicação **não** valida conflito de horário, limite de reservas nem capacidade. Quem faz isso é o banco. Erros (`RAISE EXCEPTION`) são apenas repassados ao usuário.

Para testes e demonstração, o banco deve estar populado com salas, alunos e recursos.

---

## Requisitos do banco (núcleo do projeto)

### Modelagem

- Mínimo de 5 tabelas (ex.: `usuario`, `sala`, `recurso`, `sala_recurso`, `reserva`, `log_reserva`)
- DER (conceitual e lógico) e justificativa de 3FN

### Integridade declarativa

- PK, FK (com `ON DELETE` justificado), UNIQUE, NOT NULL, CHECK
- Pelo menos um DOMAIN ou ENUM (ex.: status da reserva)
- Impedir sobreposição de reservas na mesma sala com `EXCLUDE USING gist` e `tstzrange`

### Programação no banco

- **2 triggers:** auditoria em `log_reserva` + regra de negócio (ex.: máx. 3 reservas ativas futuras, ou duração máxima)
- **2 functions/procedures:** `criar_reserva(...)` e `taxa_ocupacao(sala, mes)` (além de cancelamento na prática da app)
- Tratamento de erro com `RAISE EXCEPTION` e mensagens claras

### Consultas e desempenho

- 2 views (`v_agenda_dia`, `v_reservas_usuario`) e 1 materialized view (ocupação mensal)
- 5 consultas analíticas documentadas (JOIN, GROUP BY/HAVING, subconsulta, CTE, window function)
- Popular com pelo menos **10 mil reservas** (`generate_series` / `random()`)
- 2 índices com comparação `EXPLAIN ANALYZE` antes e depois

### Transações, concorrência e segurança

- Demonstrar com duas sessões que dois usuários não reservam o mesmo horário
- Role `app_reservas` com `EXECUTE` nas functions e `SELECT` nas views — **sem** acesso direto às tabelas

---

## Estrutura prevista do repositório

```text
sql/          # scripts DDL, functions, triggers, views, seed, roles
app/          # aplicação mínima (sem ORM)
docs/         # DER, 3FN, EXPLAIN, roteiro de concorrência
README.md
```

*(Em construção — a dupla ainda está alinhando o modelo e o SQL.)*

---

## Status

- [x] Ambiente local: PostgreSQL + pgAdmin  
- [ ] Modelagem e DDL  
- [ ] Triggers e functions  
- [ ] Views, índices e seed  
- [ ] Role `app_reservas`  
- [ ] Aplicação (4 operações)  
- [ ] Documentação e roteiro da demonstração  

---

## Como rodar (em breve)

Instruções de criação do database, carga dos scripts e execução da app serão adicionadas quando o SQL inicial estiver pronto.
