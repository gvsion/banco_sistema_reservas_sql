-- ============================================================
-- test_triggers.sql
-- Testes da Seção 3.3: Triggers (trg_validar_regras_reserva + trg_auditoria_reserva)
-- Execução segura: roda dentro de BEGIN ... ROLLBACK (não altera o banco)
-- ============================================================

BEGIN;

DO $$
DECLARE
    v_alu INTEGER;
    v_prof INTEGER;
    v_s1 INTEGER;
    v_s2 INTEGER;
    v_r1 INTEGER;
    v_r2 INTEGER;
    v_r3 INTEGER;
    v_r_tmp INTEGER;
    v_logs_antes INTEGER;
    v_logs_depois INTEGER;
    v_op operacao_log;
    v_desc TEXT;
    v_hoje DATE := (NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE;
    v_base DATE := v_hoje + 70;
    v_falhou BOOLEAN;
    v_msg TEXT;
BEGIN
    -- Dados isolados de teste
    INSERT INTO usuario (nome, email, matricula, tipo)
    VALUES ('Aluno Trigger', 'alu.trg@teste.edu.br', 'TTRG_ALU', 'ALUNO')
    RETURNING id_usuario INTO v_alu;

    INSERT INTO usuario (nome, email, matricula, tipo)
    VALUES ('Professor Trigger', 'prof.trg@teste.edu.br', 'TTRG_PROF', 'PROFESSOR')
    RETURNING id_usuario INTO v_prof;

    INSERT INTO sala (codigo, capacidade, tipo)
    VALUES ('TTRG-S1', 40, 'SALA')
    RETURNING id_sala INTO v_s1;

    INSERT INTO sala (codigo, capacidade, tipo)
    VALUES ('TTRG-S2', 30, 'LABORATORIO')
    RETURNING id_sala INTO v_s2;

    -- --------------------------------------------------------
    -- 1. Regras de horário e fuso (America/Sao_Paulo mesmo em sessão UTC)
    -- --------------------------------------------------------
    PERFORM set_config('TimeZone', 'UTC', TRUE);

    -- 1a. Campos obrigatórios nulos
    v_falhou := FALSE;
    BEGIN
        INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim)
        VALUES (NULL, v_s1, (v_base::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo', (v_base::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo');
    EXCEPTION WHEN OTHERS THEN
        v_msg := SQLERRM;
        v_falhou := (v_msg LIKE '%obrigatórios%');
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.3] Trigger deveria rejeitar campos nulos (obtido: %).', v_msg;
    END IF;

    -- 1b. data_fim <= data_inicio
    v_falhou := FALSE;
    BEGIN
        INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim)
        VALUES (
            v_alu, v_s1,
            (v_base::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo',
            (v_base::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo'
        );
    EXCEPTION WHEN OTHERS THEN
        v_msg := SQLERRM;
        v_falhou := (v_msg LIKE '%término deve ser maior%');
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.3] Trigger deveria rejeitar data_fim <= data_inicio (obtido: %).', v_msg;
    END IF;

    -- 1c. Reserva atravessando dias diferentes (22h de D até 00h de D+1 em SP)
    v_falhou := FALSE;
    BEGIN
        INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim)
        VALUES (
            v_alu, v_s1,
            (v_base::TIMESTAMP + INTERVAL '20 hours') AT TIME ZONE 'America/Sao_Paulo',
            ((v_base + 1)::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo'
        );
    EXCEPTION WHEN OTHERS THEN
        v_msg := SQLERRM;
        v_falhou := (v_msg LIKE '%mesmo dia%');
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.3] Trigger deveria rejeitar reserva em dias diferentes (obtido: %).', v_msg;
    END IF;

    -- 1d. Minutos/segundos não cheios (08:30-10:30)
    v_falhou := FALSE;
    BEGIN
        INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim)
        VALUES (
            v_alu, v_s1,
            (v_base::TIMESTAMP + INTERVAL '08 hours 30 minutes') AT TIME ZONE 'America/Sao_Paulo',
            (v_base::TIMESTAMP + INTERVAL '10 hours 30 minutes') AT TIME ZONE 'America/Sao_Paulo'
        );
    EXCEPTION WHEN OTHERS THEN
        v_msg := SQLERRM;
        v_falhou := (v_msg LIKE '%horas cheias%');
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.3] Trigger deveria rejeitar minutos não cheios (obtido: %).', v_msg;
    END IF;

    -- 1e. Fora do expediente antes das 08h (06h-08h)
    v_falhou := FALSE;
    BEGIN
        INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim)
        VALUES (
            v_alu, v_s1,
            (v_base::TIMESTAMP + INTERVAL '06 hours') AT TIME ZONE 'America/Sao_Paulo',
            (v_base::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo'
        );
    EXCEPTION WHEN OTHERS THEN
        v_msg := SQLERRM;
        v_falhou := (v_msg LIKE '%fora do expediente%');
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.3] Trigger deveria rejeitar horário antes das 08h (obtido: %).', v_msg;
    END IF;

    -- 1f. Fora do expediente após 22h (20h-23h)
    v_falhou := FALSE;
    BEGIN
        INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim)
        VALUES (
            v_alu, v_s1,
            (v_base::TIMESTAMP + INTERVAL '20 hours') AT TIME ZONE 'America/Sao_Paulo',
            (v_base::TIMESTAMP + INTERVAL '23 hours') AT TIME ZONE 'America/Sao_Paulo'
        );
    EXCEPTION WHEN OTHERS THEN
        v_msg := SQLERRM;
        v_falhou := (v_msg LIKE '%fora do expediente%');
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.3] Trigger deveria rejeitar horário após 22h (obtido: %).', v_msg;
    END IF;

    -- 1g. Hora inicial ímpar (09h-11h)
    v_falhou := FALSE;
    BEGIN
        INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim)
        VALUES (
            v_alu, v_s1,
            (v_base::TIMESTAMP + INTERVAL '09 hours') AT TIME ZONE 'America/Sao_Paulo',
            (v_base::TIMESTAMP + INTERVAL '11 hours') AT TIME ZONE 'America/Sao_Paulo'
        );
    EXCEPTION WHEN OTHERS THEN
        v_msg := SQLERRM;
        v_falhou := (v_msg LIKE '%hora par%');
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.3] Trigger deveria rejeitar início em hora ímpar (obtido: %).', v_msg;
    END IF;

    -- 1h. Duração não múltipla de 2h (08h-11h = 3h)
    v_falhou := FALSE;
    BEGIN
        INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim)
        VALUES (
            v_alu, v_s1,
            (v_base::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo',
            (v_base::TIMESTAMP + INTERVAL '11 hours') AT TIME ZONE 'America/Sao_Paulo'
        );
    EXCEPTION WHEN OTHERS THEN
        v_msg := SQLERRM;
        v_falhou := (v_msg LIKE '%múltiplos de 2 horas%');
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.3] Trigger deveria rejeitar duração não múltipla de 2h (obtido: %).', v_msg;
    END IF;

    -- 1i. Dia inteiro válido (08h-22h = 14h) sob sessão UTC -> DEVE passar!
    INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim)
    VALUES (
        v_alu, v_s1,
        (v_base::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo',
        (v_base::TIMESTAMP + INTERVAL '22 hours') AT TIME ZONE 'America/Sao_Paulo'
    )
    RETURNING id_reserva INTO v_r1;

    -- Restaura timezone da sessão
    PERFORM set_config('TimeZone', 'America/Sao_Paulo', TRUE);

    -- --------------------------------------------------------
    -- 2. Limite de reservas ativas futuras: ALUNO (3) e PROFESSOR (5)
    -- --------------------------------------------------------
    -- Aluno já tem v_r1 (1/3). Cria 2ª e 3ª:
    INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim)
    VALUES (
        v_alu, v_s1,
        ((v_base + 1)::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo',
        ((v_base + 1)::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo'
    )
    RETURNING id_reserva INTO v_r2;

    INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim)
    VALUES (
        v_alu, v_s1,
        ((v_base + 2)::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo',
        ((v_base + 2)::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo'
    )
    RETURNING id_reserva INTO v_r3;

    -- 4ª reserva ativa futura de ALUNO -> DEVE falhar
    SELECT COUNT(*) INTO v_logs_antes FROM log_reserva;
    v_falhou := FALSE;
    BEGIN
        INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim)
        VALUES (
            v_alu, v_s1,
            ((v_base + 3)::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo',
            ((v_base + 3)::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo'
        );
    EXCEPTION WHEN OTHERS THEN
        v_msg := SQLERRM;
        v_falhou := (v_msg LIKE '%Limite atingido: ALUNO pode ter no máximo 3 reservas ativas futuras.%');
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.3] Trigger deveria bloquear 4ª reserva futura de ALUNO (obtido: %).', v_msg;
    END IF;

    -- Garante que erro na trigger BEFORE não sujou log_reserva
    SELECT COUNT(*) INTO v_logs_depois FROM log_reserva;
    IF v_logs_depois <> v_logs_antes THEN
        RAISE EXCEPTION '[3.3] Tentativa rejeitada pela trigger não deveria gerar log_reserva.';
    END IF;

    -- Editar (UPDATE) reserva existente quando ALUNO já tem 3/3 -> DEVE ser permitido
    UPDATE reserva
    SET id_sala = v_s2,
        data_inicio = ((v_base + 2)::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo',
        data_fim = ((v_base + 2)::TIMESTAMP + INTERVAL '12 hours') AT TIME ZONE 'America/Sao_Paulo'
    WHERE id_reserva = v_r3;

    -- Reserva PASSADA inserida diretamente NÃO entra na cota futura do aluno (3/3)
    INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim)
    VALUES (
        v_alu, v_s2,
        ((v_hoje - 10)::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo',
        ((v_hoje - 10)::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo'
    );

    -- Cancelar 1 reserva futura do ALUNO libera vaga para criar outra
    UPDATE reserva SET status = 'CANCELADA' WHERE id_reserva = v_r2;

    INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim)
    VALUES (
        v_alu, v_s1,
        ((v_base + 3)::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo',
        ((v_base + 3)::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo'
    )
    RETURNING id_reserva INTO v_r_tmp;

    -- PROFESSOR: 5 reservas ativas futuras permitidas, 6ª bloqueada
    FOR i IN 1..5 LOOP
        INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim)
        VALUES (
            v_prof, v_s2,
            ((v_base + 10 + i)::TIMESTAMP + INTERVAL '14 hours') AT TIME ZONE 'America/Sao_Paulo',
            ((v_base + 10 + i)::TIMESTAMP + INTERVAL '16 hours') AT TIME ZONE 'America/Sao_Paulo'
        );
    END LOOP;

    v_falhou := FALSE;
    BEGIN
        INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim)
        VALUES (
            v_prof, v_s2,
            ((v_base + 20)::TIMESTAMP + INTERVAL '14 hours') AT TIME ZONE 'America/Sao_Paulo',
            ((v_base + 20)::TIMESTAMP + INTERVAL '16 hours') AT TIME ZONE 'America/Sao_Paulo'
        );
    EXCEPTION WHEN OTHERS THEN
        v_msg := SQLERRM;
        v_falhou := (v_msg LIKE '%Limite atingido: PROFESSOR pode ter no máximo 5 reservas ativas futuras.%');
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.3] Trigger deveria bloquear 6ª reserva futura de PROFESSOR (obtido: %).', v_msg;
    END IF;

    -- --------------------------------------------------------
    -- 3. Imutabilidade pós-cancelamento e integridade do cancelamento
    -- --------------------------------------------------------
    -- Não pode alterar outros campos durante o cancelamento
    v_falhou := FALSE;
    BEGIN
        UPDATE reserva
        SET status = 'CANCELADA', id_sala = v_s2
        WHERE id_reserva = v_r1;
    EXCEPTION WHEN OTHERS THEN
        v_msg := SQLERRM;
        v_falhou := (v_msg LIKE '%Não é permitido alterar usuário, sala ou horários durante o cancelamento%');
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.3] Trigger deveria bloquear mudança de campos durante cancelamento (obtido: %).', v_msg;
    END IF;

    -- Reserva CANCELADA (v_r2) não pode ser reativada nem alterada
    v_falhou := FALSE;
    BEGIN
        UPDATE reserva SET status = 'ATIVA' WHERE id_reserva = v_r2;
    EXCEPTION WHEN OTHERS THEN
        v_msg := SQLERRM;
        v_falhou := (v_msg LIKE '%já está cancelada e não pode ser alterada%');
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.3] Trigger deveria bloquear reativação de reserva cancelada (obtido: %).', v_msg;
    END IF;

    -- --------------------------------------------------------
    -- 4. Trigger de Auditoria (trg_auditoria_reserva -> log_reserva)
    -- --------------------------------------------------------
    -- v_r3 teve 1 CRIACAO + 1 ALTERACAO
    SELECT COUNT(*) INTO v_logs_antes FROM log_reserva WHERE id_reserva = v_r3 AND operacao = 'CRIACAO';
    SELECT COUNT(*) INTO v_logs_depois FROM log_reserva WHERE id_reserva = v_r3 AND operacao = 'ALTERACAO';
    IF v_logs_antes <> 1 OR v_logs_depois <> 1 THEN
        RAISE EXCEPTION '[3.3] Esperado 1 CRIACAO e 1 ALTERACAO para v_r3 (obtido: CRIACAO=%, ALTERACAO=%).', v_logs_antes, v_logs_depois;
    END IF;

    SELECT descricao INTO v_desc
    FROM log_reserva
    WHERE id_reserva = v_r3 AND operacao = 'ALTERACAO';
    IF v_desc NOT LIKE '%->%' THEN
        RAISE EXCEPTION '[3.3] Descrição de ALTERACAO deveria conter valores antes -> depois (obtido: %).', v_desc;
    END IF;

    -- v_r2 teve 1 CRIACAO + 1 CANCELAMENTO
    SELECT operacao INTO v_op
    FROM log_reserva
    WHERE id_reserva = v_r2
    ORDER BY id_log DESC
    LIMIT 1;
    IF v_op <> 'CANCELAMENTO' THEN
        RAISE EXCEPTION '[3.3] Último log de v_r2 deveria ser CANCELAMENTO (obtido: %).', v_op;
    END IF;

    -- UPDATE no-op (sem mudança em campos relevantes) NÃO deve gerar novo log
    SELECT COUNT(*) INTO v_logs_antes FROM log_reserva WHERE id_reserva = v_r1;
    UPDATE reserva SET status = status WHERE id_reserva = v_r1;
    SELECT COUNT(*) INTO v_logs_depois FROM log_reserva WHERE id_reserva = v_r1;
    IF v_logs_depois <> v_logs_antes THEN
        RAISE EXCEPTION '[3.3] UPDATE sem alteração relevante não deveria gerar log duplicado.';
    END IF;

    RAISE NOTICE 'OK [test_triggers.sql]: todas as verificações das triggers de regras e auditoria passaram.';
END $$;

ROLLBACK;
