# Decisões de Programação no Banco — Fase 2

Este documento registra e justifica as escolhas técnicas adotadas na programação do banco ([sql/trigger_regras.sql](../sql/trigger_regras.sql), [sql/trigger_auditoria.sql](../sql/trigger_auditoria.sql) e [sql/functions.sql](../sql/functions.sql)) para atender à seção **3.3 Programação no banco** (e às exigências correlatas das seções **2** e **3.5**) do enunciado do projeto.

---

## 0. Organização Modular dos Scripts SQL

Separamos a programação do banco em **três arquivos organizados por responsabilidade**:
- [sql/trigger_regras.sql](../sql/trigger_regras.sql): trigger `BEFORE` responsável pelas invariantes de domínio da tabela `reserva`.
- [sql/trigger_auditoria.sql](../sql/trigger_auditoria.sql): trigger `AFTER` dedicada à trilha de auditoria em `log_reserva`.
- [sql/functions.sql](../sql/functions.sql): interface pública da aplicação (`criar_reserva`, `cancelar_reserva` e `taxa_ocupacao`).

Essa divisão evita um arquivo monolítico, facilita a leitura na avaliação oral e mantém cada camada isolada para execução após [sql/schema.sql](../sql/schema.sql).

---

## 1. Por que usar `FUNCTION` em vez de `PROCEDURE`?

O enunciado permite *functions* ou *procedures* para `criar_reserva(...)`, cancelamento e `taxa_ocupacao(sala, mes)`. Optamos por **`FUNCTION`** em todas elas pelos seguintes motivos técnicos no PostgreSQL:

1. **Atomicidade transacional nativa e savepoints internos (`EXCEPTION`):** toda execução de `SELECT criar_reserva(...)` já roda atomicamente dentro de uma transação. Além disso, o bloco `BEGIN ... EXCEPTION WHEN exclusion_violation THEN ... END;` cria um *subtransaction/savepoint* interno que captura o erro bruto `23P01` do índice GiST (`sem_conflito`) e o converte em uma mensagem clara com `RAISE EXCEPTION`, sem vazar detalhes internos de constraint para a aplicação.
2. **Compatibilidade com o teste de concorrência em duas sessões (Seção 3.5):** em PostgreSQL, uma `PROCEDURE` que executa `COMMIT` interno **não pode** ser chamada dentro de um bloco `BEGIN ... COMMIT` explícito (gera erro `invalid transaction termination`). Ao usar `FUNCTION`, podemos abrir `BEGIN; SELECT criar_reserva(...);` em duas sessões paralelas do `psql` para demonstrar o bloqueio concorrente antes do `COMMIT`.
3. **Retorno direto e simplicidade sem ORM:** `criar_reserva` retorna diretamente o `id_reserva` gerado (`INTEGER`) e `taxa_ocupacao` retorna o percentual (`NUMERIC(5,2)`), facilitando o consumo em `SELECT` puro via driver nativo (`psycopg`, `pg` ou `JDBC`).
4. **Alinhamento direto com permissões (Seção 3.5):** o enunciado pede especificamente *"permissão apenas de `EXECUTE` nas functions e `SELECT` nas views"* para a role `app_reservas`.

---

## 2. Por que usar `SECURITY DEFINER` com `SET search_path = public, pg_temp`?

Na seção **3.5**, a aplicação conectará com a role `app_reservas`, que **não terá permissão direta** (`SELECT`, `INSERT`, `UPDATE`, `DELETE`) nas tabelas `usuario`, `sala`, `reserva` e `log_reserva`.

- Se as functions usassem o padrão `SECURITY INVOKER`, a chamada `SELECT criar_reserva(...)` feita por `app_reservas` falharia com `permission denied for table reserva`, pois o `INSERT` interno rodaria com os privilégios do chamador.
- Com **`SECURITY DEFINER`**, a function executa com os privilégios do proprietário que a criou (dono das tabelas), expondo apenas a operação controlada sem abrir acesso direto às tabelas.
- O parâmetro **`SET search_path = public, pg_temp`** segue a recomendação oficial de segurança do PostgreSQL para funções `SECURITY DEFINER`, impedindo ataques de sequestro de esquema (*search_path hijacking*).

---

## 3. Divisão de Responsabilidades: Trigger (`BEFORE`) vs. Function (`criar_reserva`)

As regras de negócio foram distribuídas intencionalmente entre duas camadas dentro do próprio banco:

| Regra | Onde fica | Por que fica nessa camada? |
|---|---|---|
| Imutabilidade pós-cancelamento (`CANCELADA` não edita/reativa) | Trigger `BEFORE` (`trg_validar_regras_reserva`) | Invariante absoluta de integridade da tabela `reserva`, válida inclusive para comandos administrativos diretos. |
| Expediente (`08h–22h`, mesmo dia, fuso `America/Sao_Paulo`) e blocos múltiplos de 2h (`2h` até `14h` = dia inteiro) | Trigger `BEFORE` (`trg_validar_regras_reserva`) | Garante que nenhuma reserva quebrada (ex.: `09h–11h` ou `08h–11h`) fragmente os 7 blocos diários de 2h nem ultrapasse o expediente institucional, permitindo reservar de 1 bloco (`2h`) até o dia inteiro (`08h–22h` = `14h`) caso a sala esteja livre. |
| Limite de reservas ativas futuras (`3` para `ALUNO`, `5` para `PROFESSOR`) | Trigger `BEFORE` (`trg_validar_regras_reserva`) | Impede monopólio da agenda futura e aproveita a distinção semântica do `ENUM tipo_usuario`. Filtrar por `data_inicio > NOW()` restringe o limite às reservas futuras, permitindo carregar `>= 10.000` reservas históricas na Fase 3 sem violar o teto. |
| Bloqueio de reserva no passado (`p_data_inicio < NOW()`) | Function `criar_reserva` | Impede que a aplicação agende horários retroativos em produção, mas permite que scripts administrativos de carga inicial (`generate_series` na Seção 3.4) populem meses anteriores para relatórios analíticos sem precisar desabilitar triggers (`DISABLE TRIGGER`). |
| Validação de capacidade (`p_qtd_pessoas <= sala.capacidade`) | Function `criar_reserva` | Atende à regra da Seção 2 (*"quem valida capacidade é o banco"*) sem adicionar colunas desnecessárias em `reserva`, mantendo o `schema.sql` e a 3FN intactos. |
| Prevenção de conflito de horário na mesma sala | Constraint `EXCLUDE USING gist (sem_conflito)` + tradução em `criar_reserva` | O índice GiST garante bloqueio físico sob alta concorrência (inclusive se alguém tentar reservar o dia inteiro `08h–22h` em uma sala que já tem `14h–16h` ocupada), enquanto `criar_reserva` traduz o `SQLSTATE 23P01` em mensagem legível ao usuário. |

---

## 4. Controle de Concorrência na Contagem de Reservas Futuras (`FOR NO KEY UPDATE`)

Sob o nível de isolamento padrão do PostgreSQL (`READ COMMITTED`), uma verificação simples com `SELECT COUNT(*) FROM reserva WHERE id_usuario = ...` dentro de uma trigger sofre de uma condição de corrida (*phantom/write skew*):

- Se um `ALUNO` já possui **2** reservas futuras e dispara **2 requisições simultâneas** em sessões paralelas, ambas leriam `COUNT(*) = 2` (pois nenhuma comitou ainda), ambas passariam na validação `< 3` e o aluno terminaria com **4** reservas ativas futuras!
- **Solução adotada:** na trigger `fn_validar_regras_reserva()`, buscamos o tipo do usuário com:
  ```sql
  SELECT tipo INTO v_tipo_usuario
  FROM usuario
  WHERE id_usuario = NEW.id_usuario
  FOR NO KEY UPDATE;
  ```
- Isso adquire um *row-level lock* exclusivamente no registro daquele usuário em `usuario`, serializando inserções concorrentes **do mesmo usuário** sem travar reservas simultâneas de outros usuários (e usando `FOR NO KEY UPDATE` para não bloquear verificações de chave estrangeira em leituras).

---

## 5. Auditoria Automática e Trilha Imutável (`log_reserva`)

A proteção do histórico combina três mecanismos complementares do banco:

1. **Trigger `AFTER INSERT OR UPDATE` (`trg_auditoria_reserva`):** dispara apenas **depois** que todas as validações da trigger `BEFORE` e todas as constraints (`CHECK`, `FK` e `EXCLUDE USING gist`) passaram com sucesso.
   - `INSERT` registra `operacao = 'CRIACAO'`.
   - `UPDATE` mudando `status` de `'ATIVA'` para `'CANCELADA'` registra `operacao = 'CANCELAMENTO'`.
   - Demais `UPDATE`s com alteração efetiva em qualquer dado relevante (`id_usuario`, `id_sala`, `data_inicio`, `data_fim` ou `status`) registram `operacao = 'ALTERACAO'` com os valores anteriores e novos.
2. **Cancelamento lógico (`cancelar_reserva`):** cancelar não executa `DELETE FROM reserva`; executa `UPDATE reserva SET status = 'CANCELADA'`, preservando a linha original e liberando automaticamente a vaga na sala graças ao predicado `WHERE (status = 'ATIVA')` da constraint `sem_conflito`.
3. **Bloqueio de deleção física (`ON DELETE RESTRICT`):** como toda reserva recebe ao menos o log de `'CRIACAO'` no momento em que nasce, a FK `fk_log_reserva_reserva (ON DELETE RESTRICT)` impede que alguém apague fisicamente a reserva em `reserva`, garantindo rastreabilidade permanente.

---

## 6. Matemática e Desempenho de `taxa_ocupacao(id_sala, mes)`

A função `taxa_ocupacao(p_id_sala INTEGER, p_mes VARCHAR(7))` foi projetada em total simetria com a regra da grade de horários:

1. **Coerência de escala (0% a 100%):** como a trigger permite reservas apenas entre `08:00` e `22:00` (**14 horas úteis por dia**, equivalentes a 7 blocos de 2h), adotar `dias_no_mes * 14h` como denominador significa que uma sala ocupada em todos os horários possíveis do mês atinge exatamente **`100.00%`** (se usássemos `24h/dia`, a ocupação máxima real nunca passaria de `58.33%`, distorcendo o indicador gerencial).
2. **Independência de fuso horário da sessão:** os limites do mês (`v_inicio_mes` e `v_fim_mes`) são construídos explicitamente no fuso institucional `'America/Sao_Paulo'` via `to_date(...)` e `::TIMESTAMP AT TIME ZONE 'America/Sao_Paulo'`, evitando divergências caso a aplicação cliente conecte em `UTC`.
3. **Recorte defensivo nas bordas do mês (`GREATEST` / `LEAST`):** o tempo ocupado é somado usando `LEAST(data_fim, v_fim_mes) - GREATEST(data_inicio, v_inicio_mes)`, garantindo exatidão mesmo na hipótese de registros históricos importados na virada de mês.
4. **Reaproveitamento do índice GiST existente:** o filtro `id_sala = p_id_sala AND status = 'ATIVA' AND tstzrange(data_inicio, data_fim, '[)') && tstzrange(v_inicio_mes, v_fim_mes, '[)')` casa exatamente com a assinatura do índice parcial GiST criado pela constraint `sem_conflito`, acelerando o cálculo mensal mesmo com dezenas de milhares de reservas na tabela.
