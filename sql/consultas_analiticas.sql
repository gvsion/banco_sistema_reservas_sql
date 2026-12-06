-- ============================================================
-- consultas_analiticas.sql
-- 5 consultas analíticas documentadas em docs/consultas_analiticas.md:
--   1. JOIN múltiplo (5 tabelas)
--   2. GROUP BY + HAVING
--   3. Subconsulta (escalar + tabela derivada)
--   4. CTE (WITH encadeada)
--   5. Window Function (RANK, FIRST_VALUE e LAG)
-- Pré-requisitos: banco populado (seed_inicial.sql + seed_reservas.sql)
-- ============================================================

-- ------------------------------------------------------------
-- CONSULTA 1 — JOIN múltiplo
-- Pergunta: Quais reservas ativas futuras existem em laboratórios
-- equipados com 'Computador Desktop', detalhando usuário, sala,
-- quantidade de computadores e janela de horário?
-- ------------------------------------------------------------
SELECT
    r.id_reserva,
    s.codigo AS codigo_laboratorio,
    s.capacidade,
    sr.quantidade AS qtd_computadores,
    (r.data_inicio AT TIME ZONE 'America/Sao_Paulo')::DATE AS data_reserva,
    to_char(r.data_inicio AT TIME ZONE 'America/Sao_Paulo', 'HH24:MI') AS hora_inicio,
    to_char(r.data_fim AT TIME ZONE 'America/Sao_Paulo', 'HH24:MI') AS hora_fim,
    u.nome AS responsavel,
    u.tipo AS perfil_usuario
FROM reserva r
INNER JOIN usuario u       ON u.id_usuario = r.id_usuario
INNER JOIN sala s          ON s.id_sala = r.id_sala
INNER JOIN sala_recurso sr ON sr.id_sala = s.id_sala
INNER JOIN recurso rec     ON rec.id_recurso = sr.id_recurso
WHERE r.status = 'ATIVA'
  AND r.data_inicio > NOW()
  AND s.tipo = 'LABORATORIO'
  AND rec.nome = 'Computador Desktop'
ORDER BY r.data_inicio, s.codigo;


-- ------------------------------------------------------------
-- CONSULTA 2 — GROUP BY + HAVING
-- Pergunta: Quais usuários possuem histórico relevante (>= 300
-- reservas) e taxa de cancelamento acima de 15%?
-- ------------------------------------------------------------
SELECT
    u.id_usuario,
    u.nome,
    u.matricula,
    u.tipo,
    COUNT(*) AS total_reservas,
    COUNT(*) FILTER (WHERE r.status = 'ATIVA') AS total_ativas,
    COUNT(*) FILTER (WHERE r.status = 'CANCELADA') AS total_canceladas,
    ROUND(
        (COUNT(*) FILTER (WHERE r.status = 'CANCELADA')::NUMERIC / COUNT(*)) * 100,
        2
    ) AS taxa_cancelamento_pct
FROM usuario u
INNER JOIN reserva r ON r.id_usuario = u.id_usuario
GROUP BY u.id_usuario, u.nome, u.matricula, u.tipo
HAVING COUNT(*) >= 300
   AND (COUNT(*) FILTER (WHERE r.status = 'CANCELADA')::NUMERIC / COUNT(*)) * 100 > 15.0
ORDER BY taxa_cancelamento_pct DESC, total_canceladas DESC;


-- ------------------------------------------------------------
-- CONSULTA 3 — Subconsulta (escalar + tabela derivada no HAVING)
-- Pergunta: Quais salas acumularam, nos últimos 12 meses, um
-- total de horas reservadas (ativas) acima da média geral das
-- salas da instituição?
-- ------------------------------------------------------------
SELECT
    s.codigo AS codigo_sala,
    s.tipo AS tipo_sala,
    s.capacidade,
    COUNT(r.id_reserva) AS total_reservas_ativas,
    ROUND(
        SUM(EXTRACT(EPOCH FROM (r.data_fim - r.data_inicio)) / 3600.0),
        2
    ) AS total_horas_reservadas
FROM sala s
INNER JOIN reserva r ON r.id_sala = s.id_sala
WHERE r.status = 'ATIVA'
  AND r.data_inicio >= NOW() - INTERVAL '12 months'
  AND r.data_inicio < NOW()
GROUP BY s.id_sala, s.codigo, s.tipo, s.capacidade
HAVING SUM(EXTRACT(EPOCH FROM (r.data_fim - r.data_inicio)) / 3600.0) > (
    SELECT AVG(sub.horas_sala)
    FROM (
        SELECT
            s2.id_sala,
            COALESCE(
                SUM(EXTRACT(EPOCH FROM (r2.data_fim - r2.data_inicio)) / 3600.0),
                0
            ) AS horas_sala
        FROM sala s2
        LEFT JOIN reserva r2
            ON r2.id_sala = s2.id_sala
           AND r2.status = 'ATIVA'
           AND r2.data_inicio >= NOW() - INTERVAL '12 months'
           AND r2.data_inicio < NOW()
        GROUP BY s2.id_sala
    ) AS sub
)
ORDER BY total_horas_reservadas DESC;


-- ------------------------------------------------------------
-- CONSULTA 4 — CTE (WITH com duas etapas encadeadas)
-- Pergunta: Como a demanda se distribui por faixa horária
-- (08h–20h) e tipo de espaço (SALA vs. LABORATORIO), incluindo
-- taxa de cancelamento e participação percentual na categoria?
-- ------------------------------------------------------------
WITH base_faixas AS (
    SELECT
        s.tipo AS tipo_sala,
        to_char(r.data_inicio AT TIME ZONE 'America/Sao_Paulo', 'HH24:00') AS faixa_inicio,
        COUNT(*) AS total_reservas,
        COUNT(*) FILTER (WHERE r.status = 'ATIVA') AS total_ativas,
        COUNT(*) FILTER (WHERE r.status = 'CANCELADA') AS total_canceladas
    FROM reserva r
    INNER JOIN sala s ON s.id_sala = r.id_sala
    GROUP BY
        s.tipo,
        to_char(r.data_inicio AT TIME ZONE 'America/Sao_Paulo', 'HH24:00')
),
totais_categoria AS (
    SELECT
        tipo_sala,
        SUM(total_ativas) AS ativas_categoria
    FROM base_faixas
    GROUP BY tipo_sala
)
SELECT
    b.tipo_sala,
    b.faixa_inicio,
    b.total_reservas,
    b.total_ativas,
    b.total_canceladas,
    ROUND((b.total_canceladas::NUMERIC / b.total_reservas) * 100, 2) AS taxa_cancelamento_pct,
    ROUND((b.total_ativas::NUMERIC / t.ativas_categoria) * 100, 2) AS participacao_categoria_pct
FROM base_faixas b
INNER JOIN totais_categoria t ON t.tipo_sala = b.tipo_sala
ORDER BY b.tipo_sala, b.faixa_inicio;


-- ------------------------------------------------------------
-- CONSULTA 5 — Window Functions (RANK, FIRST_VALUE e LAG)
-- Pergunta: Qual o ranking mensal de ocupação das salas dentro
-- de cada categoria (SALA / LABORATORIO) nos últimos 3 meses
-- fechados, mostrando a distância para a líder e a variação em
-- pontos percentuais em relação ao mês anterior?
-- ------------------------------------------------------------
WITH historico_com_variacao AS (
    SELECT
        mes,
        id_sala,
        codigo_sala,
        tipo_sala,
        total_reservas,
        horas_ocupadas,
        taxa_ocupacao_pct,
        LAG(taxa_ocupacao_pct) OVER (
            PARTITION BY id_sala
            ORDER BY mes
        ) AS taxa_mes_anterior
    FROM mv_ocupacao_mensal
)
SELECT
    mes,
    tipo_sala,
    RANK() OVER (
        PARTITION BY mes, tipo_sala
        ORDER BY taxa_ocupacao_pct DESC, horas_ocupadas DESC
    ) AS posicao_categoria,
    codigo_sala,
    total_reservas,
    horas_ocupadas,
    taxa_ocupacao_pct,
    ROUND(
        taxa_ocupacao_pct - FIRST_VALUE(taxa_ocupacao_pct) OVER (
            PARTITION BY mes, tipo_sala
            ORDER BY taxa_ocupacao_pct DESC, horas_ocupadas DESC
        ),
        2
    ) AS dif_para_lider_pp,
    ROUND(taxa_ocupacao_pct - taxa_mes_anterior, 2) AS variacao_mes_anterior_pp
FROM historico_com_variacao
WHERE mes >= to_char(date_trunc('month', NOW() AT TIME ZONE 'America/Sao_Paulo') - INTERVAL '3 months', 'YYYY-MM')
  AND mes <= to_char(date_trunc('month', NOW() AT TIME ZONE 'America/Sao_Paulo') - INTERVAL '1 month', 'YYYY-MM')
ORDER BY mes DESC, tipo_sala, posicao_categoria, codigo_sala;
