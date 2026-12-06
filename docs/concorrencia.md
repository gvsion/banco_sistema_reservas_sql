# Demonstração de Transações e Concorrência — Duas Sessões Simultâneas

Este documento apresenta a fundamentação técnica, o roteiro reproduzível em **duas sessões simultâneas** (no **pgAdmin** ou via **`psql`**) e a validação dos mecanismos de controle de concorrência do **Sistema de Reserva de Salas e Laboratórios** (Seção **3.5** do enunciado).

---

## 1. Por que validar conflito na aplicação (`SELECT` antes de `INSERT`) falha?

Sob o nível de isolamento padrão do PostgreSQL (`READ COMMITTED`), uma checagem manual feita na aplicação (ou mesmo em uma function sem lock/constraint) sofre da clássica condição de corrida **TOCTOU (*Time-of-Check to Time-of-Use*)**:

1. Sessão A executa `SELECT COUNT(*) FROM reserva WHERE ...` → vê `0` conflitos.
2. Antes de A confirmar (`COMMIT`), Sessão B executa o mesmo `SELECT` → também vê `0` conflitos.
3. Ambas executam `INSERT` e `COMMIT` → **dupla reserva no mesmo horário e sala**.

### Como o nosso banco resolve isso atomicamente

O projeto protege contra duas classes distintas de concorrência diretamente no PostgreSQL:

| Cenário de Concorrência | Mecanismo no PostgreSQL | Onde está implementado |
|---|---|---|
| **Cenário 1 (obrigatório):** 2 usuários tentam reservar a **mesma sala no mesmo horário** simultaneamente | Constraint `sem_conflito` com **`EXCLUDE USING gist (id_sala WITH =, tstzrange(data_inicio, data_fim, '[)') WITH &&) WHERE (status = 'ATIVA')`** + tradução de `exclusion_violation` (`SQLSTATE 23P01`) | [sql/schema.sql](../sql/schema.sql) e [sql/functions.sql](../sql/functions.sql) |
| **Cenário 2 (complementar):** o **mesmo usuário** dispara 2 reservas simultâneas em salas diferentes tentando burlar o limite (`3 ALUNO` / `5 PROFESSOR`) | Lock de linha **`SELECT tipo FROM usuario WHERE id_usuario = NEW.id_usuario FOR NO KEY UPDATE`** antes do `COUNT(*)` | [sql/trigger_regras.sql](../sql/trigger_regras.sql) |

No **Cenário 1**, quando a Sessão A executa o `INSERT` (ainda sem `COMMIT`), a entrada é registrada no índice GiST da constraint `sem_conflito`. Quando a Sessão B tenta inserir um intervalo que se sobrepõe na mesma sala, o PostgreSQL detecta a colisão no índice e coloca a **Sessão B em espera (*blocking wait*)** até que a transação da Sessão A finalize:
- Se **Sessão A faz `COMMIT`** → Sessão B desbloqueia e falha imediatamente com `SQLSTATE 23P01` (`"Conflito de horário: a sala ... já está reservada nesse período."`).
- Se **Sessão A faz `ROLLBACK`** → Sessão B desbloqueia e **consegue** concluir a reserva normalmente.

---

## 2. Pré-requisitos

Banco populado seguindo a ordem oficial:
`schema.sql` → `trigger_regras.sql` → `trigger_auditoria.sql` → `functions.sql` → `views_reserva.sql` → `seed_inicial.sql` → `seed_reservas.sql` → `roles.sql`.

> [!TIP]
> Os comandos abaixo buscam `id_usuario` e `id_sala` dinamicamente pelas próprias views (`v_reservas_usuario` e `mv_ocupacao_mensal`), funcionando tanto sob a role `app_reservas` quanto independentemente do valor inicial das sequences `SERIAL`.
> Com o [seed_inicial.sql](../sql/seed_inicial.sql) e o [seed_reservas.sql](../sql/seed_reservas.sql):
> - `ALU2026001` possui exatamente **2** reservas ativas futuras.
> - `ALU2026002` e `ALU2026003` possuem **<= 2** reservas ativas futuras.
> - `SALA-101`, `SALA-102` e `SALA-103` estão livres em `CURRENT_DATE + 15` e `CURRENT_DATE + 17`.

---

## 3. Roteiro 1 (Principal) — Dois Usuários Reservando o Mesmo Horário na Mesma Sala

### Como abrir duas sessões no pgAdmin
1. Clique com o botão direito no banco (ex.: `sistema_reservas`) → **Query Tool** → esta será a **Sessão A**.
2. Repita o passo clicando novamente com o botão direito no mesmo banco → **Query Tool** → abrirá uma segunda aba com conexão independente (**Sessão B**).
3. *(Opcional — alternativa via terminal)* Abra dois terminais e conecte em ambos com:
   ```bash
   psql -U app_reservas -d sistema_reservas -h localhost
   ```

### Sequência de execução (`T1` a `T5`)

#### `T1` — Na **Sessão A**, abra a transação e crie a reserva (SEM dar `COMMIT` ainda):
```sql
SET ROLE app_reservas;

BEGIN;

SELECT criar_reserva(
    (SELECT id_usuario FROM v_reservas_usuario WHERE matricula = 'ALU2026002' LIMIT 1),
    (SELECT id_sala FROM mv_ocupacao_mensal WHERE codigo_sala = 'SALA-101' LIMIT 1),
    ((CURRENT_DATE + 15)::TIMESTAMP + INTERVAL '14 hours') AT TIME ZONE 'America/Sao_Paulo',
    ((CURRENT_DATE + 15)::TIMESTAMP + INTERVAL '16 hours') AT TIME ZONE 'America/Sao_Paulo',
    20
) AS id_reserva_sessao_a;
```
- **Resultado esperado em A:** retorna imediatamente um `id_reserva` (ex.: `13179`), mas a transação continua aberta (`idle in transaction`).

#### `T2` — Na **Sessão B** (enquanto A ainda NÃO deu `COMMIT`), tente reservar a mesma sala em horário sobreposto (`14:00–16:00` ou `14:00–18:00`):
```sql
SET ROLE app_reservas;

BEGIN;

SELECT criar_reserva(
    (SELECT id_usuario FROM v_reservas_usuario WHERE matricula = 'ALU2026003' LIMIT 1),
    (SELECT id_sala FROM mv_ocupacao_mensal WHERE codigo_sala = 'SALA-101' LIMIT 1),
    ((CURRENT_DATE + 15)::TIMESTAMP + INTERVAL '14 hours') AT TIME ZONE 'America/Sao_Paulo',
    ((CURRENT_DATE + 15)::TIMESTAMP + INTERVAL '16 hours') AT TIME ZONE 'America/Sao_Paulo',
    15
) AS id_reserva_sessao_b;
```
- **Resultado esperado em B:** a consulta **fica travada em execução** (`Waiting for the query to complete...` no pgAdmin), aguardando o desfecho da transação da Sessão A no índice GiST (`sem_conflito`).

#### `T3` — *(Opcional, em uma 3ª aba como `postgres`)* Inspecione o bloqueio ativo:
```sql
SELECT pid, usename, state, wait_event_type, wait_event, query
FROM pg_stat_activity
WHERE datname = current_database()
  AND pid <> pg_backend_pid();
```
- A Sessão B aparecerá com `state = 'active'` e `wait_event_type = 'Lock'` (`transactionid`).

#### `T4` — Volte à **Sessão A** e confirme a transação:
```sql
COMMIT;
RESET ROLE;
```
- **Resultado esperado em A:** `COMMIT` bem-sucedido.
- **Resultado imediato em B:** assim que A confirma, a Sessão B **desbloqueia e falha automaticamente** com:
  ```text
  ERROR:  Conflito de horário: a sala SALA-101 já está reservada nesse período.
  SQL state: 23P01
  ```

#### `T5` — Na **Sessão B**, encerre a transação abortada:
```sql
ROLLBACK;
RESET ROLE;
```

### Variação (Desfecho com `ROLLBACK` na Sessão A)
Repetindo `T1` e `T2` em outro horário (ex.: `CURRENT_DATE + 16`, `14:00–16:00`) e executando **`ROLLBACK;`** em `T4` na Sessão A:
- A Sessão B desbloqueia imediatamente e **conclui a reserva com sucesso**, retornando o `id_reserva` gerado. Ao executar `COMMIT;` em B, a reserva da Sessão B é persistida.

### Verificação de Consistência após o Roteiro 1
```sql
-- Deve exibir apenas 1 reserva ATIVA (do usuário 2) na SALA-101 para CURRENT_DATE + 15
SELECT id_reserva, codigo_sala, data_reserva, hora_inicio, hora_fim, nome_usuario
FROM v_agenda_dia
WHERE codigo_sala = 'SALA-101'
  AND data_reserva = CURRENT_DATE + 15;
```
E, como `postgres`, conferindo a auditoria:
```sql
-- Deve existir apenas 1 registro CRIACAO para essa reserva (a tentativa bloqueada de B não suja log_reserva)
SELECT l.id_log, l.id_reserva, l.operacao, l.descricao, l.data_operacao
FROM log_reserva l
JOIN reserva r ON r.id_reserva = l.id_reserva
JOIN sala s ON s.id_sala = r.id_sala
WHERE s.codigo = 'SALA-101'
  AND (r.data_inicio AT TIME ZONE 'America/Sao_Paulo')::DATE = CURRENT_DATE + 15
ORDER BY l.id_log;
```

---

## 4. Roteiro 2 (Complementar) — Concorrência no Limite de Reservas Futuras do Mesmo Usuário

Demonstra a eficácia do `FOR NO KEY UPDATE` na tabela `usuario` ([trigger_regras.sql](../sql/trigger_regras.sql)), impedindo que o aluno `ALU2026001` (`id_usuario = 1`, que já possui **2** reservas futuras do seed) consiga criar **2 novas reservas simultâneas** em salas diferentes (o que o deixaria com 4, violando o teto de 3).

1. **Sessão A (`BEGIN;` sem `COMMIT`):**
   ```sql
   SET ROLE app_reservas;
   BEGIN;
   SELECT criar_reserva(
       (SELECT id_usuario FROM v_reservas_usuario WHERE matricula = 'ALU2026001' LIMIT 1),
       (SELECT id_sala FROM mv_ocupacao_mensal WHERE codigo_sala = 'SALA-102' LIMIT 1),
       ((CURRENT_DATE + 17)::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo',
       ((CURRENT_DATE + 17)::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo',
       10
   );
   ```
   → Retorna o `id_reserva` da 3ª reserva futura e segura o lock `FOR NO KEY UPDATE` na linha do usuário `ALU2026001`.

2. **Sessão B (simultaneamente, em outra sala `SALA-103`):**
   ```sql
   SET ROLE app_reservas;
   BEGIN;
   SELECT criar_reserva(
       (SELECT id_usuario FROM v_reservas_usuario WHERE matricula = 'ALU2026001' LIMIT 1),
       (SELECT id_sala FROM mv_ocupacao_mensal WHERE codigo_sala = 'SALA-103' LIMIT 1),
       ((CURRENT_DATE + 17)::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo',
       ((CURRENT_DATE + 17)::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo',
       10
   );
   ```
   → Fica **bloqueada aguardando** o lock na linha do usuário `ALU2026001`.

3. **Sessão A executa `COMMIT;`:**
   → Sessão B desbloqueia, reconta as reservas futuras (agora vê `3 >= 3`) e falha imediatamente com:
   ```text
   ERROR:  Limite atingido: ALUNO pode ter no máximo 3 reservas ativas futuras.
   ```

4. **Sessão B executa `ROLLBACK; RESET ROLE;`** e **Sessão A executa `RESET ROLE;`**.

---

## 5. Registro do Resultado Observado (Execução no pgAdmin)

- **Ambiente:** PostgreSQL local via **pgAdmin** (2 abas independentes da Query Tool operando sob `SET ROLE app_reservas;`).
- **Roteiro 1 (Conflito na mesma sala `SALA-101`, `14:00–16:00` em `CURRENT_DATE + 15`):**
  - **Sessão A (`T1`):** executou `BEGIN; SELECT criar_reserva(...)` para `ALU2026002` (Bruno Henrique Silva) na `SALA-101`; retornou o `id_reserva` imediatamente e manteve a transação aberta sem `COMMIT`.
  - **Sessão B (`T2`):** ao tentar reservar o mesmo horário na `SALA-101` para `ALU2026003` (Camila Ferreira Lima), a execução ficou **bloqueada em espera** no pgAdmin aguardando o desfecho da transação da Sessão A no índice GiST (`sem_conflito`).
  - **Sessão A (`T4` — `COMMIT;`):** confirmou a reserva com sucesso.
  - **Sessão B (desbloqueio imediato após `T4`):** falhou automaticamente com `SQLSTATE 23P01` e mensagem amigável traduzida por `criar_reserva`:
    ```text
    ERROR:  Conflito de horário: a sala SALA-101 já está reservada nesse período.
    SQL state: 23P01
    ```
  - **Sessão B (`T5`):** encerrada com `ROLLBACK; RESET ROLE;`.
  - **Verificação final (`v_agenda_dia`):** retornou **apenas 1 reserva ativa** para `SALA-101` na data testada (pertencente a `ALU2026002`), comprovando integridade total sob concorrência sem validação na aplicação.
- **Roteiro 2 (Lock `FOR NO KEY UPDATE` no limite do `ALUNO`):** roteiro pronto acima para demonstração adicional na apresentação oral (garantindo que o mesmo usuário não ultrapasse o limite de reservas futuras em requisições paralelas em salas distintas).
