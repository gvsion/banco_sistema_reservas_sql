# Justificativa de Normalização (3FN)

Este documento comprova que o esquema relacional definido em [sql/01_schema.sql](../sql/01_schema.sql) para o **Sistema de Reserva de Salas e Laboratórios** atende integralmente à **Terceira Forma Normal (3FN)**.

---

## 1. Critérios de Normalização Aplicados

- **1FN (Primeira Forma Normal):** todos os atributos possuem valores atômicos (indivisíveis) e não existem atributos multivalorados nem grupos repetitivos.
- **2FN (Segunda Forma Normal):** está na 1FN e todo atributo não-chave depende **totalmente** da chave primária (sem dependências parciais em chaves compostas).
- **3FN (Terceira Forma Normal):** está na 2FN e não existem **dependências transitivas** entre atributos não-chave (nenhum atributo não-chave determina outro atributo não-chave; toda dependência funcional não trivial $X \to A$ tem $X$ como superchave ou $A$ como atributo primo).

---

## 2. Análise Tabela por Tabela

### 2.1 `usuario`
- **Colunas:** `id_usuario (PK)`, `nome`, `email (UNIQUE)`, `matricula (UNIQUE)`, `tipo`
- **Chaves candidatas:** `{id_usuario}`, `{email}`, `{matricula}`
- **Dependências funcionais:**
  - `id_usuario -> nome, email, matricula, tipo`
  - `email -> id_usuario, nome, matricula, tipo`
  - `matricula -> id_usuario, nome, email, tipo`
- **1FN:** todos os campos são atômicos e monovalorados.
- **2FN:** chave primária simples (`id_usuario`), portanto não há possibilidade de dependência parcial.
- **3FN:** não há dependência entre atributos não-chave (`nome` não determina `tipo` nem vice-versa). Embora `email` e `matricula` determinem os demais atributos, ambos são **chaves candidatas** (`UNIQUE NOT NULL`), logo são superchaves e não violam a 3FN.

---

### 2.2 `sala`
- **Colunas:** `id_sala (PK)`, `codigo (UNIQUE)`, `capacidade`, `tipo`
- **Chaves candidatas:** `{id_sala}`, `{codigo}`
- **Dependências funcionais:**
  - `id_sala -> codigo, capacidade, tipo`
  - `codigo -> id_sala, capacidade, tipo`
- **1FN:** todos os atributos são atômicos. Os recursos disponíveis na sala não são armazenados em uma coluna multivalorada (ex.: lista separada por vírgula), mas sim em uma tabela própria (`recurso`) vinculada por `sala_recurso`.
- **2FN:** chave primária simples (`id_sala`).
- **3FN:** `capacidade` e `tipo` (`SALA` ou `LABORATORIO`) são independentes entre si e dependem exclusivamente da chave da sala (ou de sua chave candidata `codigo`).

---

### 2.3 `recurso`
- **Colunas:** `id_recurso (PK)`, `nome (UNIQUE)`, `descricao`
- **Chaves candidatas:** `{id_recurso}`, `{nome}`
- **Dependências funcionais:**
  - `id_recurso -> nome, descricao`
  - `nome -> id_recurso, descricao`
- **1FN:** atributos atômicos e monovalorados.
- **2FN:** chave primária simples (`id_recurso`).
- **3FN:** `descricao` depende apenas da chave do recurso. Separar o catálogo de recursos nesta tabela evita repetir `nome` e `descricao` em cada sala que possua o mesmo item (evitando anomalias de inserção, atualização e exclusão).

---

### 2.4 `sala_recurso`
- **Colunas:** `id_sala (PK, FK)`, `id_recurso (PK, FK)`, `quantidade`
- **Chave primária composta:** `(id_sala, id_recurso)`
- **Dependência funcional:**
  - `(id_sala, id_recurso) -> quantidade`
- **1FN:** decompõe o relacionamento N:N entre `sala` e `recurso`, eliminando grupos repetitivos.
- **2FN (ponto crítico por ter PK composta):** o único atributo não-chave (`quantidade`) depende **integralmente** da combinação `(id_sala, id_recurso)` — representa quantas unidades daquele recurso específico existem naquela sala específica. Nem `id_sala` isoladamente nem `id_recurso` isoladamente determina `quantidade`. Atributos que dependem só da sala (`codigo`, `capacidade`, `tipo`) ou só do recurso (`nome`, `descricao`) ficam nas tabelas `sala` e `recurso`, garantindo ausência de dependência parcial.
- **3FN:** existe apenas um atributo não-chave (`quantidade`), inexistindo dependência transitiva.

---

### 2.5 `reserva`
- **Colunas:** `id_reserva (PK)`, `id_usuario (FK)`, `id_sala (FK)`, `data_inicio`, `data_fim`, `status`, `data_criacao`
- **Dependência funcional:**
  - `id_reserva -> id_usuario, id_sala, data_inicio, data_fim, status, data_criacao`
- **1FN:** todos os atributos são atômicos.
- **2FN:** chave primária simples (`id_reserva`).
- **3FN:**
  - A tabela armazena apenas as chaves estrangeiras `id_usuario` e `id_sala`, sem duplicar atributos descritivos do usuário (`nome`, `email`, `matricula`) ou da sala (`codigo`, `capacidade`, `tipo`). Isso elimina dependências transitivas como `id_reserva -> id_sala -> capacidade` ou `id_reserva -> id_usuario -> nome`.
  - Não há atributos derivados ou redundantes armazenados (como `duracao` calculada a partir de `data_inicio` e `data_fim`, nem coluna duplicada `periodo` ao lado de `data_inicio` e `data_fim`). A prevenção de sobreposição usa a expressão `tstzrange(data_inicio, data_fim, '[)')` diretamente na constraint `EXCLUDE USING gist`, e cálculos agregados (como taxa de ocupação mensal) ficam em functions/views.

---

### 2.6 `log_reserva`
- **Colunas:** `id_log (PK)`, `id_reserva (FK)`, `operacao`, `descricao`, `data_operacao`
- **Dependência funcional:**
  - `id_log -> id_reserva, operacao, descricao, data_operacao`
- **1FN:** cada evento de auditoria (criação, alteração ou cancelamento) é uma linha independente com atributos atômicos, evitando histórico multivalorado dentro de `reserva`.
- **2FN:** chave primária simples (`id_log`).
- **3FN:** referencia apenas `id_reserva` via FK, sem replicar colunas de `reserva`, `usuario` ou `sala`. Os atributos `operacao`, `descricao` e `data_operacao` descrevem exclusivamente o registro de log identificado por `id_log`, sem dependências entre si.

---

## 3. Quadro Resumo de Conformidade

| Tabela | Chave Primária | Chaves Candidatas Extras | 1FN | 2FN | 3FN | Observação Principal |
|---|---|---|---|---|---|---|
| `usuario` | `id_usuario` | `email`, `matricula` | Sim | Sim | Sim | `email` e `matricula` são chaves candidatas (`UNIQUE`), não violam 3FN |
| `sala` | `id_sala` | `codigo` | Sim | Sim | Sim | Recursos extraídos para `recurso` + `sala_recurso` |
| `recurso` | `id_recurso` | `nome` | Sim | Sim | Sim | Evita duplicação de nome/descrição de recursos por sala |
| `sala_recurso` | `(id_sala, id_recurso)` | — | Sim | Sim | Sim | `quantidade` depende totalmente da chave composta (2FN) |
| `reserva` | `id_reserva` | — | Sim | Sim | Sim | Sem colunas derivadas (`periodo`/`duracao`) nem dados copiados de `usuario`/`sala` |
| `log_reserva` | `id_log` | — | Sim | Sim | Sim | Histórico 1:N separado de `reserva`, sem dependência transitiva |

---

## 4. Integridade Referencial (`ON DELETE`)

As justificativas completas das cláusulas `ON DELETE` de cada chave estrangeira estão documentadas em [docs/decisoes.md](./decisoes.md#3-política-de-on-delete-nas-chaves-estrangeiras) (`ON DELETE CASCADE` em `sala_recurso.id_sala` e `ON DELETE RESTRICT` nas demais FKs).
