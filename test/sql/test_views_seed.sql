-- ============================================================
-- test_views_seed.sql
-- Testes da Seção 3.4: Views, Materialized View, Seed (>= 10k) e Índices
-- Execução segura: roda dentro de BEGIN ... ROLLBACK (não altera o banco)
-- ============================================================

BEGIN;

DO $$
DECLARE
    v_count INTEGER;
    v_total_reservas INTEGER;
    v_total_canceladas INTEGER;
    v_logs_criacao INTEGER;
    v_logs_cancelamento INTEGER;
    v_divergencias INTEGER;
    v_mes_fechado VARCHAR(7);
    v_ociosa_reservas INTEGER;
    v_ociosa_horas NUMERIC(6, 2);
    v_ociosa_taxa NUMERIC(5, 2);
    v_u_id INTEGER;
    v_s_id INTEGER;
    v_res_id INTEGER;
    v_hoje DATE := (NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE;
    v_d_teste DATE := v_hoje + 80;
    v_hora_ini TEXT;
    v_hora_fim TEXT;
    v_duracao INTEGER;
    v_status status_reserva;
BEGIN
    -- --------------------------------------------------------
    -- 1. Validação do Seed Inicial (catálogo institucional)
    -- --------------------------------------------------------
    SELECT COUNT(*) INTO v_count FROM sala;
    IF v_count < 12 THEN
        RAISE EXCEPTION '[3.4] Seed inicial deveria ter >= 12 salas (encontrado: %).', v_count;
    END IF;

    SELECT COUNT(*) INTO v_count FROM recurso;
    IF v_count < 8 THEN
        RAISE EXCEPTION '[3.4] Seed inicial deveria ter >= 8 recursos (encontrado: %).', v_count;
    END IF;

    SELECT COUNT(*) INTO v_count FROM sala_recurso;
    IF v_count < 30 THEN
        RAISE EXCEPTION '[3.4] Seed inicial deveria popular sala_recurso (encontrado: %).', v_count;
    END IF;

    SELECT COUNT(*) INTO v_count FROM usuario;
    IF v_count < 30 THEN
        RAISE EXCEPTION '[3.4] Seed inicial deveria ter >= 30 usuários (encontrado: %).', v_count;
    END IF;

    -- --------------------------------------------------------
    -- 2. Validação do Seed Volumoso (>= 10.000 reservas + auditoria)
    -- --------------------------------------------------------
    SELECT COUNT(*) INTO v_total_reservas FROM reserva;
    IF v_total_reservas < 10000 THEN
        RAISE EXCEPTION '[3.4] Requisito >= 10.000 reservas não atendido (encontrado: %).', v_total_reservas;
    END IF;

    SELECT COUNT(*) INTO v_total_canceladas FROM reserva WHERE status = 'CANCELADA';
    IF v_total_canceladas = 0 THEN
        RAISE EXCEPTION '[3.4] Seed deveria conter reservas canceladas para demonstrar auditoria e relatórios.';
    END IF;

    SELECT COUNT(*) INTO v_logs_criacao FROM log_reserva WHERE operacao = 'CRIACAO';
    SELECT COUNT(*) INTO v_logs_cancelamento FROM log_reserva WHERE operacao = 'CANCELAMENTO';

    IF v_logs_criacao <> v_total_reservas THEN
        RAISE EXCEPTION '[3.4] Trilha de auditoria inconsistente: % reservas vs % logs CRIACAO.', v_total_reservas, v_logs_criacao;
    END IF;

    IF v_logs_cancelamento <> v_total_canceladas THEN
        RAISE EXCEPTION '[3.4] Trilha de auditoria inconsistente: % canceladas vs % logs CANCELAMENTO.', v_total_canceladas, v_logs_cancelamento;
    END IF;

    -- --------------------------------------------------------
    -- 3. Validação de mv_ocupacao_mensal (sala ociosa, índice único e simetria com taxa_ocupacao)
    -- --------------------------------------------------------
    -- Índice único obrigatório para REFRESH CONCURRENTLY
    SELECT COUNT(*) INTO v_count
    FROM pg_indexes
    WHERE schemaname = 'public'
      AND tablename = 'mv_ocupacao_mensal'
      AND indexname = 'idx_mv_ocupacao_mensal_sala_mes';
    IF v_count <> 1 THEN
        RAISE EXCEPTION '[3.4] Índice único idx_mv_ocupacao_mensal_sala_mes não encontrado.';
    END IF;

    -- SALA-301 deve aparecer com 0.00% no mês fechado mais recente
    v_mes_fechado := to_char(
        (date_trunc('month', NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE - INTERVAL '1 month')::DATE,
        'YYYY-MM'
    );

    SELECT total_reservas, horas_ocupadas, taxa_ocupacao_pct
    INTO v_ociosa_reservas, v_ociosa_horas, v_ociosa_taxa
    FROM mv_ocupacao_mensal
    WHERE codigo_sala = 'SALA-301'
      AND mes = v_mes_fechado;

    IF NOT FOUND THEN
        RAISE EXCEPTION '[3.4] SALA-301 (ociosa) deveria aparecer em mv_ocupacao_mensal no mês %.', v_mes_fechado;
    END IF;

    IF v_ociosa_reservas <> 0 OR v_ociosa_horas <> 0.00 OR v_ociosa_taxa <> 0.00 THEN
        RAISE EXCEPTION '[3.4] SALA-301 no mês % deveria estar ociosa (0 / 0.00 / 0.00%%), obtido: % / % / %%%.',
            v_mes_fechado, v_ociosa_reservas, v_ociosa_horas, v_ociosa_taxa;
    END IF;

    -- Simetria matemática exata entre mv_ocupacao_mensal e taxa_ocupacao(id_sala, mes) em todas as linhas
    SELECT COUNT(*) INTO v_divergencias
    FROM mv_ocupacao_mensal mv
    WHERE mv.taxa_ocupacao_pct <> taxa_ocupacao(mv.id_sala, mv.mes);

    IF v_divergencias <> 0 THEN
        RAISE EXCEPTION '[3.4] Encontradas % divergências entre mv_ocupacao_mensal e taxa_ocupacao().', v_divergencias;
    END IF;

    -- --------------------------------------------------------
    -- 4. Validação de v_agenda_dia e v_reservas_usuario em tempo real
    -- --------------------------------------------------------
    -- Garante que v_agenda_dia NUNCA retorna reservas canceladas
    SELECT COUNT(*) INTO v_count
    FROM v_agenda_dia v
    JOIN reserva r ON r.id_reserva = v.id_reserva
    WHERE r.status <> 'ATIVA';
    IF v_count <> 0 THEN
        RAISE EXCEPTION '[3.4] v_agenda_dia deveria listar apenas reservas ATIVAS.';
    END IF;

    -- Cria uma reserva futura, verifica aparição imediata em ambas as views, cancela e verifica remoção de v_agenda_dia
    SELECT id_usuario INTO v_u_id FROM usuario WHERE matricula = 'ALU2026006';
    SELECT id_sala INTO v_s_id FROM sala WHERE codigo = 'SALA-103';

    v_res_id := criar_reserva(
        v_u_id,
        v_s_id,
        (v_d_teste::TIMESTAMP + INTERVAL '14 hours') AT TIME ZONE 'America/Sao_Paulo',
        (v_d_teste::TIMESTAMP + INTERVAL '18 hours') AT TIME ZONE 'America/Sao_Paulo',
        10
    );

    SELECT hora_inicio, hora_fim, duracao_horas
    INTO v_hora_ini, v_hora_fim, v_duracao
    FROM v_agenda_dia
    WHERE id_reserva = v_res_id
      AND codigo_sala = 'SALA-103'
      AND data_reserva = v_d_teste;

    IF NOT FOUND OR v_hora_ini <> '14:00' OR v_hora_fim <> '18:00' OR v_duracao <> 4 THEN
        RAISE EXCEPTION '[3.4] v_agenda_dia não refletiu corretamente a reserva recém-criada (inicio=%, fim=%, duracao=%).',
            v_hora_ini, v_hora_fim, v_duracao;
    END IF;

    SELECT status INTO v_status
    FROM v_reservas_usuario
    WHERE id_reserva = v_res_id
      AND id_usuario = v_u_id;
    IF NOT FOUND OR v_status <> 'ATIVA' THEN
        RAISE EXCEPTION '[3.4] v_reservas_usuario deveria exibir a nova reserva como ATIVA.';
    END IF;

    -- Cancela e valida atualização imediata em tempo real
    PERFORM cancelar_reserva(v_res_id, v_u_id);

    SELECT COUNT(*) INTO v_count FROM v_agenda_dia WHERE id_reserva = v_res_id;
    IF v_count <> 0 THEN
        RAISE EXCEPTION '[3.4] v_agenda_dia deveria remover imediatamente reserva cancelada.';
    END IF;

    SELECT status INTO v_status FROM v_reservas_usuario WHERE id_reserva = v_res_id;
    IF NOT FOUND OR v_status <> 'CANCELADA' THEN
        RAISE EXCEPTION '[3.4] v_reservas_usuario deveria manter histórico exibindo status CANCELADA.';
    END IF;

    -- --------------------------------------------------------
    -- 5. Validação da existência dos 2 índices de desempenho (indices.sql)
    -- --------------------------------------------------------
    SELECT COUNT(*) INTO v_count
    FROM pg_indexes
    WHERE schemaname = 'public'
      AND tablename = 'reserva'
      AND indexname IN ('idx_reserva_usuario_inicio', 'idx_reserva_inicio_ativa');
    IF v_count <> 2 THEN
        RAISE EXCEPTION '[3.4] Esperados os 2 índices de indices.sql na tabela reserva (encontrados: %).', v_count;
    END IF;

    RAISE NOTICE 'OK [test_views_seed.sql]: todas as verificações de views, MV, seed (>= 10k) e índices passaram.';
END $$;

ROLLBACK;
