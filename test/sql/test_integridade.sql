-- ============================================================
-- test_integridade.sql
-- Testes das Seções 3.1 (Modelagem) e 3.2 (Integridade Declarativa)
-- Execução segura: roda dentro de BEGIN ... ROLLBACK (não altera o banco)
-- ============================================================

BEGIN;

DO $$
DECLARE
    v_count INTEGER;
    v_u1 INTEGER;
    v_u2 INTEGER;
    v_s1 INTEGER;
    v_s2 INTEGER;
    v_s_temp INTEGER;
    v_rec1 INTEGER;
    v_res1 INTEGER;
    v_res2 INTEGER;
    v_hoje DATE := (NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE;
    v_d1 DATE := v_hoje + 60;
    v_falhou BOOLEAN;
BEGIN
    -- --------------------------------------------------------
    -- 1. Seção 3.1: Extensão btree_gist, 6 tabelas e 4 ENUMs
    -- --------------------------------------------------------
    SELECT COUNT(*) INTO v_count
    FROM pg_extension
    WHERE extname = 'btree_gist';
    IF v_count <> 1 THEN
        RAISE EXCEPTION '[3.2] Extensão btree_gist não está instalada.';
    END IF;

    SELECT COUNT(*) INTO v_count
    FROM information_schema.tables
    WHERE table_schema = 'public'
      AND table_type = 'BASE TABLE'
      AND table_name IN ('usuario', 'sala', 'recurso', 'sala_recurso', 'reserva', 'log_reserva');
    IF v_count <> 6 THEN
        RAISE EXCEPTION '[3.1] Esperadas 6 tabelas base no schema public, encontrado: %.', v_count;
    END IF;

    SELECT COUNT(*) INTO v_count
    FROM pg_type t
    JOIN pg_namespace n ON n.oid = t.typnamespace
    WHERE n.nspname = 'public'
      AND t.typtype = 'e'
      AND t.typname IN ('tipo_usuario', 'tipo_sala', 'status_reserva', 'operacao_log');
    IF v_count <> 4 THEN
        RAISE EXCEPTION '[3.2] Esperados 4 tipos ENUM no schema public, encontrado: %.', v_count;
    END IF;

    -- Confirma existência das constraints declarativas obrigatórias
    SELECT COUNT(*) INTO v_count
    FROM pg_constraint
    WHERE conname IN (
        'ck_sala_capacidade_positiva',
        'ck_sala_recurso_quantidade_positiva',
        'ck_reserva_periodo_valido',
        'sem_conflito'
    );
    IF v_count <> 4 THEN
        RAISE EXCEPTION '[3.2] Nem todas as constraints esperadas (CHECK/EXCLUDE) existem. Encontradas: %.', v_count;
    END IF;

    -- --------------------------------------------------------
    -- 2. Preparação de dados isolados para testes de integridade
    -- --------------------------------------------------------
    INSERT INTO usuario (nome, email, matricula, tipo)
    VALUES ('Teste Integridade 1', 'int1@teste.edu.br', 'TINT001', 'ALUNO')
    RETURNING id_usuario INTO v_u1;

    INSERT INTO usuario (nome, email, matricula, tipo)
    VALUES ('Teste Integridade 2', 'int2@teste.edu.br', 'TINT002', 'PROFESSOR')
    RETURNING id_usuario INTO v_u2;

    INSERT INTO sala (codigo, capacidade, tipo)
    VALUES ('TINT-S1', 30, 'SALA')
    RETURNING id_sala INTO v_s1;

    INSERT INTO sala (codigo, capacidade, tipo)
    VALUES ('TINT-S2', 20, 'LABORATORIO')
    RETURNING id_sala INTO v_s2;

    INSERT INTO recurso (nome, descricao)
    VALUES ('Recurso Teste Integridade', 'Item isolado de teste')
    RETURNING id_recurso INTO v_rec1;

    INSERT INTO sala_recurso (id_sala, id_recurso, quantidade)
    VALUES (v_s1, v_rec1, 2);

    -- --------------------------------------------------------
    -- 3. Validação de ENUMs (rejeitar valores inválidos)
    -- --------------------------------------------------------
    v_falhou := FALSE;
    BEGIN
        EXECUTE 'INSERT INTO usuario (nome, email, matricula, tipo) VALUES (''X'', ''x@t.br'', ''TX1'', ''VISITANTE'')';
    EXCEPTION WHEN invalid_text_representation THEN
        v_falhou := TRUE;
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.2] ENUM tipo_usuario deveria rejeitar valor inválido.';
    END IF;

    v_falhou := FALSE;
    BEGIN
        EXECUTE 'INSERT INTO sala (codigo, capacidade, tipo) VALUES (''TINT-INV'', 10, ''AUDITORIO'')';
    EXCEPTION WHEN invalid_text_representation THEN
        v_falhou := TRUE;
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.2] ENUM tipo_sala deveria rejeitar valor inválido.';
    END IF;

    -- --------------------------------------------------------
    -- 4. Validação de UNIQUE, PK composta e NOT NULL
    -- --------------------------------------------------------
    -- UNIQUE usuario.email
    v_falhou := FALSE;
    BEGIN
        INSERT INTO usuario (nome, email, matricula, tipo)
        VALUES ('Dup Email', 'int1@teste.edu.br', 'TINT999', 'ALUNO');
    EXCEPTION WHEN unique_violation THEN
        v_falhou := TRUE;
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.2] UNIQUE em usuario.email deveria bloquear duplicidade.';
    END IF;

    -- UNIQUE usuario.matricula
    v_falhou := FALSE;
    BEGIN
        INSERT INTO usuario (nome, email, matricula, tipo)
        VALUES ('Dup Mat', 'dup@teste.edu.br', 'TINT001', 'ALUNO');
    EXCEPTION WHEN unique_violation THEN
        v_falhou := TRUE;
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.2] UNIQUE em usuario.matricula deveria bloquear duplicidade.';
    END IF;

    -- UNIQUE sala.codigo
    v_falhou := FALSE;
    BEGIN
        INSERT INTO sala (codigo, capacidade, tipo) VALUES ('TINT-S1', 15, 'SALA');
    EXCEPTION WHEN unique_violation THEN
        v_falhou := TRUE;
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.2] UNIQUE em sala.codigo deveria bloquear duplicidade.';
    END IF;

    -- UNIQUE recurso.nome
    v_falhou := FALSE;
    BEGIN
        INSERT INTO recurso (nome) VALUES ('Recurso Teste Integridade');
    EXCEPTION WHEN unique_violation THEN
        v_falhou := TRUE;
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.2] UNIQUE em recurso.nome deveria bloquear duplicidade.';
    END IF;

    -- PK composta em sala_recurso (id_sala, id_recurso)
    v_falhou := FALSE;
    BEGIN
        INSERT INTO sala_recurso (id_sala, id_recurso, quantidade) VALUES (v_s1, v_rec1, 5);
    EXCEPTION WHEN unique_violation THEN
        v_falhou := TRUE;
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.2] PK composta (id_sala, id_recurso) deveria bloquear duplicidade.';
    END IF;

    -- NOT NULL em usuario.nome
    v_falhou := FALSE;
    BEGIN
        INSERT INTO usuario (nome, email, matricula, tipo) VALUES (NULL, 'nn@t.br', 'TNN1', 'ALUNO');
    EXCEPTION WHEN not_null_violation THEN
        v_falhou := TRUE;
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.2] NOT NULL em usuario.nome deveria bloquear NULL.';
    END IF;

    -- --------------------------------------------------------
    -- 5. Validação de CHECK constraints
    -- --------------------------------------------------------
    -- sala.capacidade > 0
    v_falhou := FALSE;
    BEGIN
        INSERT INTO sala (codigo, capacidade, tipo) VALUES ('TINT-CAP0', 0, 'SALA');
    EXCEPTION WHEN check_violation THEN
        v_falhou := TRUE;
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.2] CHECK ck_sala_capacidade_positiva deveria rejeitar capacidade <= 0.';
    END IF;

    -- sala_recurso.quantidade > 0
    v_falhou := FALSE;
    BEGIN
        INSERT INTO sala_recurso (id_sala, id_recurso, quantidade) VALUES (v_s2, v_rec1, 0);
    EXCEPTION WHEN check_violation THEN
        v_falhou := TRUE;
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.2] CHECK ck_sala_recurso_quantidade_positiva deveria rejeitar quantidade <= 0.';
    END IF;

    -- --------------------------------------------------------
    -- 6. Validação das políticas ON DELETE (CASCADE vs RESTRICT)
    -- --------------------------------------------------------
    -- ON DELETE CASCADE: remover sala sem reservas apaga sala_recurso
    INSERT INTO sala (codigo, capacidade, tipo)
    VALUES ('TINT-TEMP-DEL', 10, 'SALA')
    RETURNING id_sala INTO v_s_temp;

    INSERT INTO sala_recurso (id_sala, id_recurso, quantidade)
    VALUES (v_s_temp, v_rec1, 3);

    DELETE FROM sala WHERE id_sala = v_s_temp;

    SELECT COUNT(*) INTO v_count FROM sala_recurso WHERE id_sala = v_s_temp;
    IF v_count <> 0 THEN
        RAISE EXCEPTION '[3.2] ON DELETE CASCADE em sala_recurso(id_sala) não removeu os vínculos.';
    END IF;

    -- ON DELETE RESTRICT: recurso ainda alocado em sala_recurso (SQLSTATE 23001)
    v_falhou := FALSE;
    BEGIN
        DELETE FROM recurso WHERE id_recurso = v_rec1;
    EXCEPTION WHEN restrict_violation THEN
        v_falhou := TRUE;
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.2] ON DELETE RESTRICT em sala_recurso(id_recurso) deveria bloquear deleção de recurso alocado.';
    END IF;

    -- Cria uma reserva válida para testar RESTRICT em usuario, sala e log_reserva
    INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim)
    VALUES (
        v_u1,
        v_s1,
        (v_d1::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo',
        (v_d1::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo'
    )
    RETURNING id_reserva INTO v_res1;

    -- ON DELETE RESTRICT: usuario com reserva (SQLSTATE 23001)
    v_falhou := FALSE;
    BEGIN
        DELETE FROM usuario WHERE id_usuario = v_u1;
    EXCEPTION WHEN restrict_violation THEN
        v_falhou := TRUE;
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.2] ON DELETE RESTRICT em reserva(id_usuario) deveria bloquear deleção.';
    END IF;

    -- ON DELETE RESTRICT: sala com reserva (SQLSTATE 23001)
    v_falhou := FALSE;
    BEGIN
        DELETE FROM sala WHERE id_sala = v_s1;
    EXCEPTION WHEN restrict_violation THEN
        v_falhou := TRUE;
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.2] ON DELETE RESTRICT em reserva(id_sala) deveria bloquear deleção.';
    END IF;

    -- ON DELETE RESTRICT: reserva com log_reserva (protege trilha de auditoria, SQLSTATE 23001)
    v_falhou := FALSE;
    BEGIN
        DELETE FROM reserva WHERE id_reserva = v_res1;
    EXCEPTION WHEN restrict_violation THEN
        v_falhou := TRUE;
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.2] ON DELETE RESTRICT em log_reserva(id_reserva) deveria bloquear deleção física de reserva.';
    END IF;

    -- --------------------------------------------------------
    -- 7. Validação de EXCLUDE USING gist (sem_conflito)
    -- --------------------------------------------------------
    -- 7a. Sobreposição exata (08h-10h na mesma sala v_s1) -> deve falhar (23P01)
    v_falhou := FALSE;
    BEGIN
        INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim)
        VALUES (
            v_u2, v_s1,
            (v_d1::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo',
            (v_d1::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo'
        );
    EXCEPTION WHEN exclusion_violation THEN
        v_falhou := TRUE;
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.2] EXCLUDE sem_conflito deveria bloquear sobreposição exata.';
    END IF;

    -- 7b. Sobreposição parcial / englobando reserva existente (08h-12h vs 08h-10h) -> deve falhar
    v_falhou := FALSE;
    BEGIN
        INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim)
        VALUES (
            v_u2, v_s1,
            (v_d1::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo',
            (v_d1::TIMESTAMP + INTERVAL '12 hours') AT TIME ZONE 'America/Sao_Paulo'
        );
    EXCEPTION WHEN exclusion_violation THEN
        v_falhou := TRUE;
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.2] EXCLUDE sem_conflito deveria bloquear sobreposição parcial.';
    END IF;

    -- 7c. Intervalo consecutivo [) (10h-12h logo após 08h-10h) -> DEVE ser permitido
    INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim)
    VALUES (
        v_u2, v_s1,
        (v_d1::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo',
        (v_d1::TIMESTAMP + INTERVAL '12 hours') AT TIME ZONE 'America/Sao_Paulo'
    )
    RETURNING id_reserva INTO v_res2;

    -- 7d. Dia inteiro (08h-22h) quando há reserva no meio (10h-12h) -> deve falhar
    v_falhou := FALSE;
    BEGIN
        INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim)
        VALUES (
            v_u2, v_s1,
            (v_d1::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo',
            (v_d1::TIMESTAMP + INTERVAL '22 hours') AT TIME ZONE 'America/Sao_Paulo'
        );
    EXCEPTION WHEN exclusion_violation THEN
        v_falhou := TRUE;
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.2] EXCLUDE sem_conflito deveria bloquear reserva de dia inteiro sobrepondo bloco existente.';
    END IF;

    -- 7e. Mesmo horário (08h-10h) em OUTRA sala (v_s2) -> DEVE ser permitido
    INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim)
    VALUES (
        v_u2, v_s2,
        (v_d1::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo',
        (v_d1::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo'
    );

    -- 7f. Após cancelar v_res1 (08h-10h em v_s1), novo agendamento no mesmo horário -> DEVE ser permitido
    UPDATE reserva SET status = 'CANCELADA' WHERE id_reserva = v_res1;

    INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim)
    VALUES (
        v_u2, v_s1,
        (v_d1::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo',
        (v_d1::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo'
    );

    RAISE NOTICE 'OK [test_integridade.sql]: todas as verificações das seções 3.1 e 3.2 passaram.';
END $$;

ROLLBACK;
