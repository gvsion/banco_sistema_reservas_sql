-- ============================================================
-- views_reserva.sql
-- Views em tempo real e Materialized View de ocupação mensal
-- Pré-requisito: sql/schema.sql
-- ============================================================

-- 1. View da agenda diária por sala (apenas reservas ATIVAS)
DROP VIEW IF EXISTS v_agenda_dia;
CREATE VIEW v_agenda_dia AS
SELECT
    r.id_reserva,
    s.id_sala,
    s.codigo AS codigo_sala,
    s.tipo AS tipo_sala,
    s.capacidade,
    (r.data_inicio AT TIME ZONE 'America/Sao_Paulo')::DATE AS data_reserva,
    to_char(r.data_inicio AT TIME ZONE 'America/Sao_Paulo', 'HH24:MI') AS hora_inicio,
    to_char(r.data_fim AT TIME ZONE 'America/Sao_Paulo', 'HH24:MI') AS hora_fim,
    (EXTRACT(EPOCH FROM (r.data_fim - r.data_inicio)) / 3600)::INTEGER AS duracao_horas,
    r.data_inicio,
    r.data_fim,
    u.id_usuario,
    u.nome AS nome_usuario,
    u.tipo AS tipo_usuario
FROM reserva r
JOIN sala s ON s.id_sala = r.id_sala
JOIN usuario u ON u.id_usuario = r.id_usuario
WHERE r.status = 'ATIVA'
ORDER BY data_reserva, s.codigo, r.data_inicio;


-- 2. View de reservas por usuário (histórico completo: ATIVA e CANCELADA)
DROP VIEW IF EXISTS v_reservas_usuario;
CREATE VIEW v_reservas_usuario AS
SELECT
    r.id_reserva,
    u.id_usuario,
    u.nome AS nome_usuario,
    u.matricula,
    u.email,
    u.tipo AS tipo_usuario,
    s.id_sala,
    s.codigo AS codigo_sala,
    s.tipo AS tipo_sala,
    (r.data_inicio AT TIME ZONE 'America/Sao_Paulo')::DATE AS data_reserva,
    to_char(r.data_inicio AT TIME ZONE 'America/Sao_Paulo', 'HH24:MI') AS hora_inicio,
    to_char(r.data_fim AT TIME ZONE 'America/Sao_Paulo', 'HH24:MI') AS hora_fim,
    (EXTRACT(EPOCH FROM (r.data_fim - r.data_inicio)) / 3600)::INTEGER AS duracao_horas,
    r.data_inicio,
    r.data_fim,
    r.status,
    r.data_criacao
FROM reserva r
JOIN usuario u ON u.id_usuario = r.id_usuario
JOIN sala s ON s.id_sala = r.id_sala
ORDER BY r.data_inicio DESC;


-- 3. Materialized View de ocupação mensal por sala (base 14h/dia: 08h às 22h)
DROP MATERIALIZED VIEW IF EXISTS mv_ocupacao_mensal;
CREATE MATERIALIZED VIEW mv_ocupacao_mensal AS
WITH meses AS (
    SELECT DISTINCT
        date_trunc('month', data_inicio AT TIME ZONE 'America/Sao_Paulo')::DATE AS inicio_mes
    FROM reserva
),
grade_sala_mes AS (
    SELECT
        s.id_sala,
        s.codigo AS codigo_sala,
        s.tipo AS tipo_sala,
        s.capacidade,
        m.inicio_mes,
        (m.inicio_mes + INTERVAL '1 month')::DATE AS fim_mes,
        to_char(m.inicio_mes, 'YYYY-MM') AS mes,
        ((m.inicio_mes + INTERVAL '1 month')::DATE - m.inicio_mes) AS dias_mes,
        (m.inicio_mes::TIMESTAMP AT TIME ZONE 'America/Sao_Paulo') AS inicio_mes_tz,
        ((m.inicio_mes + INTERVAL '1 month')::DATE::TIMESTAMP AT TIME ZONE 'America/Sao_Paulo') AS fim_mes_tz
    FROM sala s
    CROSS JOIN meses m
)
SELECT
    g.id_sala,
    g.codigo_sala,
    g.tipo_sala,
    g.capacidade,
    g.mes,
    COUNT(r.id_reserva)::INTEGER AS total_reservas,
    COALESCE(
        ROUND(
            SUM(
                EXTRACT(EPOCH FROM (
                    LEAST(r.data_fim, g.fim_mes_tz) - GREATEST(r.data_inicio, g.inicio_mes_tz)
                )) / 3600.0
            ) FILTER (WHERE r.id_reserva IS NOT NULL),
            2
        ),
        0
    )::NUMERIC(6, 2) AS horas_ocupadas,
    (g.dias_mes * 14)::NUMERIC(6, 2) AS horas_disponiveis,
    ROUND(
        (
            COALESCE(
                SUM(
                    EXTRACT(EPOCH FROM (
                        LEAST(r.data_fim, g.fim_mes_tz) - GREATEST(r.data_inicio, g.inicio_mes_tz)
                    )) / 3600.0
                ) FILTER (WHERE r.id_reserva IS NOT NULL),
                0
            )
            / (g.dias_mes * 14.0)
        ) * 100,
        2
    )::NUMERIC(5, 2) AS taxa_ocupacao_pct
FROM grade_sala_mes g
LEFT JOIN reserva r
    ON r.id_sala = g.id_sala
   AND r.status = 'ATIVA'
   AND tstzrange(r.data_inicio, r.data_fim, '[)') && tstzrange(g.inicio_mes_tz, g.fim_mes_tz, '[)')
GROUP BY
    g.id_sala,
    g.codigo_sala,
    g.tipo_sala,
    g.capacidade,
    g.mes,
    g.dias_mes
ORDER BY g.mes DESC, taxa_ocupacao_pct DESC, g.codigo_sala
WITH DATA;

-- Índice único obrigatório para permitir REFRESH MATERIALIZED VIEW CONCURRENTLY
CREATE UNIQUE INDEX idx_mv_ocupacao_mensal_sala_mes
    ON mv_ocupacao_mensal (id_sala, mes);
