-- ============================================================
-- functions.sql
-- Funções da aplicação: criar_reserva, cancelar_reserva e taxa_ocupacao
-- Pré-requisitos: sql/schema.sql, sql/trigger_regras.sql, sql/trigger_auditoria.sql
-- ============================================================

-- 1. Função para criar uma reserva validando passado, capacidade e conflito
CREATE OR REPLACE FUNCTION criar_reserva(
    p_id_usuario INTEGER,
    p_id_sala INTEGER,
    p_data_inicio TIMESTAMPTZ,
    p_data_fim TIMESTAMPTZ,
    p_qtd_pessoas INTEGER DEFAULT 1
)
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_id_reserva INTEGER;
    v_codigo_sala VARCHAR(20);
    v_capacidade INTEGER;
BEGIN
    IF p_id_usuario IS NULL OR p_id_sala IS NULL OR p_data_inicio IS NULL OR p_data_fim IS NULL OR p_qtd_pessoas IS NULL THEN
        RAISE EXCEPTION 'Todos os parâmetros são obrigatórios.';
    END IF;

    IF p_qtd_pessoas <= 0 THEN
        RAISE EXCEPTION 'A quantidade de pessoas deve ser maior que zero.';
    END IF;

    IF p_data_fim <= p_data_inicio THEN
        RAISE EXCEPTION 'O horário de término deve ser posterior ao início.';
    END IF;

    IF p_data_inicio < NOW() THEN
        RAISE EXCEPTION 'Não é possível criar reserva no passado.';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM usuario WHERE id_usuario = p_id_usuario) THEN
        RAISE EXCEPTION 'Usuário % não encontrado.', p_id_usuario;
    END IF;

    SELECT codigo, capacidade INTO v_codigo_sala, v_capacidade
    FROM sala
    WHERE id_sala = p_id_sala;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Sala % não encontrada.', p_id_sala;
    END IF;

    IF p_qtd_pessoas > v_capacidade THEN
        RAISE EXCEPTION 'A sala % comporta no máximo % pessoas.', v_codigo_sala, v_capacidade;
    END IF;

    BEGIN
        INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim)
        VALUES (p_id_usuario, p_id_sala, p_data_inicio, p_data_fim)
        RETURNING id_reserva INTO v_id_reserva;
    EXCEPTION
        WHEN exclusion_violation THEN
            RAISE EXCEPTION 'Conflito de horário: a sala % já está reservada nesse período.', v_codigo_sala
                USING ERRCODE = '23P01';
    END;

    RETURN v_id_reserva;
END;
$$;


-- 2. Função para cancelar uma reserva (cancelamento lógico)
CREATE OR REPLACE FUNCTION cancelar_reserva(
    p_id_reserva INTEGER,
    p_id_usuario INTEGER DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_id_titular INTEGER;
    v_status status_reserva;
    v_data_fim TIMESTAMPTZ;
BEGIN
    IF p_id_reserva IS NULL THEN
        RAISE EXCEPTION 'O id da reserva é obrigatório.';
    END IF;

    SELECT id_usuario, status, data_fim
    INTO v_id_titular, v_status, v_data_fim
    FROM reserva
    WHERE id_reserva = p_id_reserva
    FOR NO KEY UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Reserva % não encontrada.', p_id_reserva;
    END IF;

    IF v_status = 'CANCELADA' THEN
        RAISE EXCEPTION 'A reserva % já está cancelada.', p_id_reserva;
    END IF;

    IF p_id_usuario IS NOT NULL AND v_id_titular <> p_id_usuario THEN
        RAISE EXCEPTION 'Apenas o titular pode cancelar a reserva %.', p_id_reserva;
    END IF;

    IF v_data_fim <= NOW() THEN
        RAISE EXCEPTION 'Não é possível cancelar uma reserva que já terminou.';
    END IF;

    UPDATE reserva
    SET status = 'CANCELADA'
    WHERE id_reserva = p_id_reserva;
END;
$$;


-- 3. Função para calcular a taxa de ocupação mensal da sala (formato 'YYYY-MM')
CREATE OR REPLACE FUNCTION taxa_ocupacao(
    p_id_sala INTEGER,
    p_mes VARCHAR(7)
)
RETURNS NUMERIC(5, 2)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_data_inicio DATE;
    v_data_fim DATE;
    v_inicio_mes TIMESTAMPTZ;
    v_fim_mes TIMESTAMPTZ;
    v_dias_mes INTEGER;
    v_horas_disponiveis NUMERIC;
    v_horas_ocupadas NUMERIC;
BEGIN
    IF p_id_sala IS NULL OR p_mes IS NULL THEN
        RAISE EXCEPTION 'Informe a sala e o mês (YYYY-MM).';
    END IF;

    IF p_mes !~ '^\d{4}-(0[1-9]|1[0-2])$' THEN
        RAISE EXCEPTION 'Formato de mês inválido. Use YYYY-MM (ex: 2026-05).';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM sala WHERE id_sala = p_id_sala) THEN
        RAISE EXCEPTION 'Sala % não encontrada.', p_id_sala;
    END IF;

    v_data_inicio := to_date(p_mes || '-01', 'YYYY-MM-DD');
    v_data_fim := (v_data_inicio + INTERVAL '1 month')::DATE;
    v_dias_mes := v_data_fim - v_data_inicio;
    v_horas_disponiveis := v_dias_mes * 14.0; -- 14h por dia (08h às 22h)

    -- Limites do mês no fuso institucional (independente do fuso da sessão)
    v_inicio_mes := v_data_inicio::TIMESTAMP AT TIME ZONE 'America/Sao_Paulo';
    v_fim_mes := v_data_fim::TIMESTAMP AT TIME ZONE 'America/Sao_Paulo';

    SELECT COALESCE(
        SUM(
            EXTRACT(EPOCH FROM (
                LEAST(data_fim, v_fim_mes) - GREATEST(data_inicio, v_inicio_mes)
            )) / 3600.0
        ),
        0
    )
    INTO v_horas_ocupadas
    FROM reserva
    WHERE id_sala = p_id_sala
      AND status = 'ATIVA'
      AND tstzrange(data_inicio, data_fim, '[)') && tstzrange(v_inicio_mes, v_fim_mes, '[)');

    RETURN ROUND((v_horas_ocupadas / v_horas_disponiveis) * 100, 2);
END;
$$;
