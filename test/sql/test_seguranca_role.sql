-- ============================================================
-- test_seguranca_role.sql
-- Testes da Seção 3.5: Segurança e Princípio do Menor Privilégio (app_reservas)
-- Execução segura: roda dentro de BEGIN ... ROLLBACK (não altera o banco)
-- ============================================================

BEGIN;

DO $$
DECLARE
    v_count INTEGER;
    v_u_id INTEGER;
    v_s_id INTEGER;
    v_res_id INTEGER;
    v_taxa NUMERIC(5, 2);
    v_hoje DATE := (NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE;
    v_d_teste DATE := v_hoje + 85;
    v_tabela TEXT;
    v_seq TEXT;
    v_falhou BOOLEAN;
BEGIN
    -- --------------------------------------------------------
    -- 1. Verifica existência da role e revogação de funções internas (como admin)
    -- --------------------------------------------------------
    SELECT COUNT(*) INTO v_count FROM pg_roles WHERE rolname = 'app_reservas' AND rolcanlogin = TRUE;
    IF v_count <> 1 THEN
        RAISE EXCEPTION '[3.5] Role app_reservas (LOGIN) não encontrada.';
    END IF;

    IF has_function_privilege('app_reservas', 'fn_validar_regras_reserva()', 'EXECUTE') THEN
        RAISE EXCEPTION '[3.5] app_reservas NÃO deveria ter EXECUTE em fn_validar_regras_reserva().';
    END IF;

    IF has_function_privilege('app_reservas', 'fn_auditoria_reserva()', 'EXECUTE') THEN
        RAISE EXCEPTION '[3.5] app_reservas NÃO deveria ter EXECUTE em fn_auditoria_reserva().';
    END IF;

    IF NOT has_function_privilege('app_reservas', 'criar_reserva(integer, integer, timestamptz, timestamptz, integer)', 'EXECUTE')
       OR NOT has_function_privilege('app_reservas', 'cancelar_reserva(integer, integer)', 'EXECUTE')
       OR NOT has_function_privilege('app_reservas', 'taxa_ocupacao(integer, varchar)', 'EXECUTE') THEN
        RAISE EXCEPTION '[3.5] app_reservas deveria ter EXECUTE nas 3 functions públicas.';
    END IF;

    -- --------------------------------------------------------
    -- 2. Assume a role app_reservas na transação atual
    -- --------------------------------------------------------
    SET LOCAL ROLE app_reservas;

    -- 2a. SELECT permitido nas 3 views / materialized view
    EXECUTE 'SELECT COUNT(*) FROM v_agenda_dia' INTO v_count;
    EXECUTE 'SELECT COUNT(*) FROM v_reservas_usuario' INTO v_count;
    EXECUTE 'SELECT COUNT(*) FROM mv_ocupacao_mensal' INTO v_count;

    -- Obtém IDs apenas via views (sem ler tabelas base!)
    EXECUTE 'SELECT id_usuario FROM v_reservas_usuario WHERE matricula = ''ALU2026006'' LIMIT 1' INTO v_u_id;
    EXECUTE 'SELECT id_sala FROM mv_ocupacao_mensal WHERE codigo_sala = ''SALA-103'' LIMIT 1' INTO v_s_id;

    IF v_u_id IS NULL OR v_s_id IS NULL THEN
        RAISE EXCEPTION '[3.5] Não foi possível obter id_usuario/id_sala via views sob app_reservas.';
    END IF;

    -- 2b. EXECUTE permitido nas 3 functions públicas
    v_res_id := criar_reserva(
        v_u_id,
        v_s_id,
        (v_d_teste::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo',
        (v_d_teste::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo',
        10
    );

    PERFORM cancelar_reserva(v_res_id, v_u_id);

    v_taxa := taxa_ocupacao(v_s_id, to_char(v_hoje, 'YYYY-MM'));
    IF v_taxa IS NULL OR v_taxa < 0 THEN
        RAISE EXCEPTION '[3.5] taxa_ocupacao retornou valor inválido sob app_reservas: %.', v_taxa;
    END IF;

    -- --------------------------------------------------------
    -- 3. Acesso direto às 6 tabelas deve falhar com insufficient_privilege (42501)
    -- --------------------------------------------------------
    FOREACH v_tabela IN ARRAY ARRAY['usuario', 'sala', 'recurso', 'sala_recurso', 'reserva', 'log_reserva'] LOOP
        -- SELECT direto
        v_falhou := FALSE;
        BEGIN
            EXECUTE format('SELECT 1 FROM %I LIMIT 1', v_tabela);
        EXCEPTION WHEN insufficient_privilege THEN
            v_falhou := TRUE;
        END;
        IF NOT v_falhou THEN
            RAISE EXCEPTION '[3.5] app_reservas NÃO deveria ter SELECT direto na tabela %.', v_tabela;
        END IF;

        -- DELETE direto
        v_falhou := FALSE;
        BEGIN
            EXECUTE format('DELETE FROM %I WHERE FALSE', v_tabela);
        EXCEPTION WHEN insufficient_privilege THEN
            v_falhou := TRUE;
        END;
        IF NOT v_falhou THEN
            RAISE EXCEPTION '[3.5] app_reservas NÃO deveria ter DELETE direto na tabela %.', v_tabela;
        END IF;
    END LOOP;

    -- INSERT direto em reserva
    v_falhou := FALSE;
    BEGIN
        EXECUTE format(
            'INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim) VALUES (%s, %s, NOW() + INTERVAL ''1 day'', NOW() + INTERVAL ''1 day 2 hours'')',
            v_u_id, v_s_id
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_falhou := TRUE;
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.5] app_reservas NÃO deveria ter INSERT direto em reserva.';
    END IF;

    -- UPDATE direto em reserva
    v_falhou := FALSE;
    BEGIN
        EXECUTE 'UPDATE reserva SET status = ''CANCELADA'' WHERE FALSE';
    EXCEPTION WHEN insufficient_privilege THEN
        v_falhou := TRUE;
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.5] app_reservas NÃO deveria ter UPDATE direto em reserva.';
    END IF;

    -- --------------------------------------------------------
    -- 4. Bloqueio em sequences, CREATE no schema public e REFRESH MATERIALIZED VIEW
    -- --------------------------------------------------------
    FOREACH v_seq IN ARRAY ARRAY['usuario_id_usuario_seq', 'sala_id_sala_seq', 'recurso_id_recurso_seq', 'reserva_id_reserva_seq', 'log_reserva_id_log_seq'] LOOP
        v_falhou := FALSE;
        BEGIN
            EXECUTE format('SELECT nextval(%L)', v_seq);
        EXCEPTION WHEN insufficient_privilege THEN
            v_falhou := TRUE;
        END;
        IF NOT v_falhou THEN
            RAISE EXCEPTION '[3.5] app_reservas NÃO deveria ter acesso à sequence %.', v_seq;
        END IF;
    END LOOP;

    -- CREATE TABLE em public
    v_falhou := FALSE;
    BEGIN
        EXECUTE 'CREATE TABLE public.tabela_indevida_teste (id INT)';
    EXCEPTION WHEN insufficient_privilege THEN
        v_falhou := TRUE;
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.5] app_reservas NÃO deveria ter CREATE no schema public.';
    END IF;

    -- REFRESH MATERIALIZED VIEW (apenas owner/admin)
    v_falhou := FALSE;
    BEGIN
        EXECUTE 'REFRESH MATERIALIZED VIEW mv_ocupacao_mensal';
    EXCEPTION WHEN insufficient_privilege THEN
        v_falhou := TRUE;
    END;
    IF NOT v_falhou THEN
        RAISE EXCEPTION '[3.5] app_reservas NÃO deveria poder executar REFRESH MATERIALIZED VIEW.';
    END IF;

    RESET ROLE;

    RAISE NOTICE 'OK [test_seguranca_role.sql]: todas as verificações de segurança da role app_reservas passaram.';
END $$;

ROLLBACK;
