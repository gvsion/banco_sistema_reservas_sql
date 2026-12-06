-- ============================================================
-- test_functions.sql
-- Testes da Seção 3.3: Functions (criar_reserva, cancelar_reserva, taxa_ocupacao)
-- Execução segura: roda dentro de BEGIN ... ROLLBACK (não altera o banco)
-- ============================================================

BEGIN;

DO $$
DECLARE
    v_u1 INTEGER;
    v_u2 INTEGER;
    v_s1 INTEGER;
    v_s_math INTEGER;
    v_res_id INTEGER;
    v_res_passada INTEGER;
    v_taxa NUMERIC(5, 2);
    v_taxa_utc NUMERIC(5, 2);
    v_status status_reserva;
    v_hoje DATE := (NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE;
    v_d1 DATE := v_hoje + 90;
    v_falhou BOOLEAN;
    v_msg TEXT;
    v_sqlstate TEXT;
BEGIN
    -- Dados isolados de teste
    INSERT INTO usuario (nome, email, matricula, tipo)
    VALUES ('Usuario Func 1', 'func1@teste.edu.br', 'TFUNC001', 'PROFESSOR')
    RETURNING id_usuario INTO v_u1;

    INSERT INTO usuario (nome, email, matricula, tipo)
    VALUES ('Usuario Func 2', 'func2@teste.edu.br', 'TFUNC002', 'ALUNO')
    RETURNING id_usuario INTO v_u2;

    INSERT INTO sala (codigo, capacidade, tipo)
    VALUES ('TFUNC-S1', 25, 'SALA')
    RETURNING id_sala INTO v_s1;

    INSERT INTO sala (codigo, capacidade, tipo)
    VALUES ('TFUNC-MATH', 20, 'LABORATORIO')
    RETURNING id_sala INTO v_s_math;

    -- --------------------------------------------------------
    -- 1. criar_reserva: validações de entrada e regras de negócio
    -- --------------------------------------------------------
    -- 1a. Parâmetro nulo
    v_falhou := FALSE;
    BEGIN
        PERFORM criar_reserva(NULL, v_s1, (v_d1::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo', (v_d1::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo', 5);
    EXCEPTION WHEN OTHERS THEN
        v_msg := SQLERRM;
        v_falhou := (v_msg LIKE '%Todos os parâmetros são obrigatórios%');
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.3] criar_reserva deveria rejeitar parâmetro NULL (obtido: %).', v_msg;
    END IF;

    -- 1b. Quantidade <= 0
    v_falhou := FALSE;
    BEGIN
        PERFORM criar_reserva(v_u1, v_s1, (v_d1::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo', (v_d1::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo', 0);
    EXCEPTION WHEN OTHERS THEN
        v_msg := SQLERRM;
        v_falhou := (v_msg LIKE '%quantidade de pessoas deve ser maior que zero%');
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.3] criar_reserva deveria rejeitar qtd_pessoas <= 0 (obtido: %).', v_msg;
    END IF;

    -- 1c. data_fim <= data_inicio
    v_falhou := FALSE;
    BEGIN
        PERFORM criar_reserva(v_u1, v_s1, (v_d1::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo', (v_d1::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo', 5);
    EXCEPTION WHEN OTHERS THEN
        v_msg := SQLERRM;
        v_falhou := (v_msg LIKE '%término deve ser posterior ao início%');
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.3] criar_reserva deveria rejeitar data_fim <= data_inicio (obtido: %).', v_msg;
    END IF;

    -- 1d. Reserva no passado (< NOW())
    v_falhou := FALSE;
    BEGIN
        PERFORM criar_reserva(
            v_u1, v_s1,
            ((v_hoje - 2)::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo',
            ((v_hoje - 2)::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo',
            10
        );
    EXCEPTION WHEN OTHERS THEN
        v_msg := SQLERRM;
        v_falhou := (v_msg LIKE '%Não é possível criar reserva no passado%');
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.3] criar_reserva deveria bloquear data no passado (obtido: %).', v_msg;
    END IF;

    -- 1e. Usuário inexistente
    v_falhou := FALSE;
    BEGIN
        PERFORM criar_reserva(-999, v_s1, (v_d1::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo', (v_d1::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo', 5);
    EXCEPTION WHEN OTHERS THEN
        v_msg := SQLERRM;
        v_falhou := (v_msg LIKE '%Usuário -999 não encontrado%');
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.3] criar_reserva deveria rejeitar usuário inexistente (obtido: %).', v_msg;
    END IF;

    -- 1f. Sala inexistente
    v_falhou := FALSE;
    BEGIN
        PERFORM criar_reserva(v_u1, -999, (v_d1::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo', (v_d1::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo', 5);
    EXCEPTION WHEN OTHERS THEN
        v_msg := SQLERRM;
        v_falhou := (v_msg LIKE '%Sala -999 não encontrada%');
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.3] criar_reserva deveria rejeitar sala inexistente (obtido: %).', v_msg;
    END IF;

    -- 1g. Capacidade excedida (26 > 25)
    v_falhou := FALSE;
    BEGIN
        PERFORM criar_reserva(v_u1, v_s1, (v_d1::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo', (v_d1::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo', 26);
    EXCEPTION WHEN OTHERS THEN
        v_msg := SQLERRM;
        v_falhou := (v_msg LIKE '%A sala TFUNC-S1 comporta no máximo 25 pessoas%');
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.3] criar_reserva deveria bloquear capacidade excedida (obtido: %).', v_msg;
    END IF;

    -- 1h. Sucesso no limite exato da capacidade (25 = 25)
    v_res_id := criar_reserva(
        v_u1, v_s1,
        (v_d1::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo',
        (v_d1::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo',
        25
    );
    IF v_res_id IS NULL OR v_res_id <= 0 THEN
        RAISE EXCEPTION '[3.3] criar_reserva deveria retornar id_reserva válido.';
    END IF;

    -- 1i. Sucesso usando DEFAULT p_qtd_pessoas = 1 (bloco consecutivo 10h-12h)
    PERFORM criar_reserva(
        v_u1, v_s1,
        (v_d1::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo',
        (v_d1::TIMESTAMP + INTERVAL '12 hours') AT TIME ZONE 'America/Sao_Paulo'
    );

    -- 1j. Tradução amigável de exclusion_violation (SQLSTATE 23P01)
    v_falhou := FALSE;
    BEGIN
        PERFORM criar_reserva(
            v_u2, v_s1,
            (v_d1::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo',
            (v_d1::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo',
            10
        );
    EXCEPTION WHEN OTHERS THEN
        v_sqlstate := SQLSTATE;
        v_msg := SQLERRM;
        v_falhou := (v_sqlstate = '23P01' AND v_msg LIKE '%Conflito de horário: a sala TFUNC-S1 já está reservada nesse período.%');
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.3] criar_reserva deveria traduzir conflito para 23P01 com mensagem amigável (obtido: % / %).', v_sqlstate, v_msg;
    END IF;

    -- --------------------------------------------------------
    -- 2. cancelar_reserva: validações e cancelamento lógico
    -- --------------------------------------------------------
    -- 2a. ID nulo
    v_falhou := FALSE;
    BEGIN
        PERFORM cancelar_reserva(NULL);
    EXCEPTION WHEN OTHERS THEN
        v_msg := SQLERRM;
        v_falhou := (v_msg LIKE '%id da reserva é obrigatório%');
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.3] cancelar_reserva deveria rejeitar ID nulo (obtido: %).', v_msg;
    END IF;

    -- 2b. Reserva inexistente
    v_falhou := FALSE;
    BEGIN
        PERFORM cancelar_reserva(-999);
    EXCEPTION WHEN OTHERS THEN
        v_msg := SQLERRM;
        v_falhou := (v_msg LIKE '%Reserva -999 não encontrada%');
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.3] cancelar_reserva deveria rejeitar reserva inexistente (obtido: %).', v_msg;
    END IF;

    -- 2c. Outro usuário tentando cancelar reserva de v_u1
    v_falhou := FALSE;
    BEGIN
        PERFORM cancelar_reserva(v_res_id, v_u2);
    EXCEPTION WHEN OTHERS THEN
        v_msg := SQLERRM;
        v_falhou := (v_msg LIKE '%Apenas o titular pode cancelar%');
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.3] cancelar_reserva deveria bloquear não-titular (obtido: %).', v_msg;
    END IF;

    -- 2d. Reserva já encerrada no passado não pode ser cancelada
    INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim)
    VALUES (
        v_u1, v_s1,
        ((v_hoje - 3)::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo',
        ((v_hoje - 3)::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo'
    )
    RETURNING id_reserva INTO v_res_passada;

    v_falhou := FALSE;
    BEGIN
        PERFORM cancelar_reserva(v_res_passada, v_u1);
    EXCEPTION WHEN OTHERS THEN
        v_msg := SQLERRM;
        v_falhou := (v_msg LIKE '%já terminou%');
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.3] cancelar_reserva deveria bloquear reserva encerrada (obtido: %).', v_msg;
    END IF;

    -- 2e. Cancelamento válido pelo titular
    PERFORM cancelar_reserva(v_res_id, v_u1);

    SELECT status INTO v_status FROM reserva WHERE id_reserva = v_res_id;
    IF v_status <> 'CANCELADA' THEN
        RAISE EXCEPTION '[3.3] Status deveria ser CANCELADA após cancelar_reserva.';
    END IF;

    -- 2f. Tentar cancelar novamente reserva já cancelada
    v_falhou := FALSE;
    BEGIN
        PERFORM cancelar_reserva(v_res_id, v_u1);
    EXCEPTION WHEN OTHERS THEN
        v_msg := SQLERRM;
        v_falhou := (v_msg LIKE '%já está cancelada%');
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.3] cancelar_reserva deveria rejeitar reserva já cancelada (obtido: %).', v_msg;
    END IF;

    -- --------------------------------------------------------
    -- 3. taxa_ocupacao(id_sala, mes): validações e matemática (14h/dia)
    -- --------------------------------------------------------
    -- 3a. Parâmetros nulos
    v_falhou := FALSE;
    BEGIN
        PERFORM taxa_ocupacao(NULL, '2025-01');
    EXCEPTION WHEN OTHERS THEN
        v_msg := SQLERRM;
        v_falhou := (v_msg LIKE '%Informe a sala e o mês%');
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.3] taxa_ocupacao deveria rejeitar NULL (obtido: %).', v_msg;
    END IF;

    -- 3b. Formatos inválidos de mês
    FOREACH v_msg IN ARRAY ARRAY['2025-13', '2025-00', '05-2025', '2025/05', '2025-5'] LOOP
        v_falhou := FALSE;
        BEGIN
            PERFORM taxa_ocupacao(v_s_math, v_msg);
        EXCEPTION WHEN OTHERS THEN
            v_falhou := (SQLERRM LIKE '%Formato de mês inválido%');
        END;
        IF NOT v_falhou THEN
            RAISE EXCEPTION '[3.3] taxa_ocupacao deveria rejeitar mês inválido "%".', v_msg;
        END IF;
    END LOOP;

    -- 3c. Sala inexistente
    v_falhou := FALSE;
    BEGIN
        PERFORM taxa_ocupacao(-999, '2025-01');
    EXCEPTION WHEN OTHERS THEN
        v_msg := SQLERRM;
        v_falhou := (v_msg LIKE '%Sala -999 não encontrada%');
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.3] taxa_ocupacao deveria rejeitar sala inexistente (obtido: %).', v_msg;
    END IF;

    -- 3d. Sala vazia retorna exatamente 0.00%
    v_taxa := taxa_ocupacao(v_s_math, '2024-01');
    IF v_taxa <> 0.00 THEN
        RAISE EXCEPTION '[3.3] Sala ociosa deveria retornar 0.00%% (obtido: %).', v_taxa;
    END IF;

    -- 3e. Matemática exata em mês de 31 dias (2024-01 => 31 * 14 = 434h)
    --     Insere 14h ATIVA + 2h CANCELADA => apenas 14h contam => ROUND(14/434*100, 2) = 3.23
    INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim)
    VALUES (
        v_u1, v_s_math,
        TIMESTAMP '2024-01-10 08:00:00' AT TIME ZONE 'America/Sao_Paulo',
        TIMESTAMP '2024-01-10 22:00:00' AT TIME ZONE 'America/Sao_Paulo'
    );

    INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim)
    VALUES (
        v_u1, v_s_math,
        TIMESTAMP '2024-01-11 08:00:00' AT TIME ZONE 'America/Sao_Paulo',
        TIMESTAMP '2024-01-11 10:00:00' AT TIME ZONE 'America/Sao_Paulo'
    )
    RETURNING id_reserva INTO v_res_id;
    UPDATE reserva SET status = 'CANCELADA' WHERE id_reserva = v_res_id;

    v_taxa := taxa_ocupacao(v_s_math, '2024-01');
    IF v_taxa <> 3.23 THEN
        RAISE EXCEPTION '[3.3] taxa_ocupacao em 2024-01 (14h/434h) deveria ser 3.23%% (obtido: %).', v_taxa;
    END IF;

    -- 3f. Fevereiro bissexto (2024-02 => 29 * 14 = 406h; 14h => ROUND(14/406*100, 2) = 3.45)
    INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim)
    VALUES (
        v_u1, v_s_math,
        TIMESTAMP '2024-02-29 08:00:00' AT TIME ZONE 'America/Sao_Paulo',
        TIMESTAMP '2024-02-29 22:00:00' AT TIME ZONE 'America/Sao_Paulo'
    );
    v_taxa := taxa_ocupacao(v_s_math, '2024-02');
    IF v_taxa <> 3.45 THEN
        RAISE EXCEPTION '[3.3] taxa_ocupacao em 2024-02 bissexto (14h/406h) deveria ser 3.45%% (obtido: %).', v_taxa;
    END IF;

    -- 3g. Independência de fuso horário da sessão (UTC vs America/Sao_Paulo)
    PERFORM set_config('TimeZone', 'UTC', TRUE);
    v_taxa_utc := taxa_ocupacao(v_s_math, '2024-02');
    PERFORM set_config('TimeZone', 'America/Sao_Paulo', TRUE);
    IF v_taxa_utc <> v_taxa THEN
        RAISE EXCEPTION '[3.3] taxa_ocupacao variou com o fuso da sessão (SP=% vs UTC=%).', v_taxa, v_taxa_utc;
    END IF;

    RAISE NOTICE 'OK [test_functions.sql]: todas as verificações de criar_reserva, cancelar_reserva e taxa_ocupacao passaram.';
END $$;

ROLLBACK;
