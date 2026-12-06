-- ============================================================
-- seed_reservas.sql
-- Massa volumosa (>= 10.000 reservas) via generate_series/random()
-- + reservas futuras de demonstração via criar_reserva()
-- + atualização da materialized view mv_ocupacao_mensal
-- Pré-requisitos: schema.sql, trigger_regras.sql, trigger_auditoria.sql,
--                 functions.sql, views_reserva.sql, seed_inicial.sql
-- ============================================================

BEGIN;

-- Semente fixa para reprodutibilidade da massa entre ambientes da dupla
SELECT setseed(0.42);

-- ------------------------------------------------------------
-- 1. Carga histórica (~12.500 a 13.500 reservas nos últimos ~13 meses)
--    - Grade cartesiana (sala x dia x slot de 2h das 08h às 20h)
--      garante zero sobreposições (sem_conflito) e 100% conformidade
--      com trigger_regras.sql sem precisar desabilitar triggers.
--    - Datas passadas (<= hoje - 6 dias) não acionam o limite futuro.
--    - SALA-301 permanece ociosa (0%) no mês fechado mais recente para
--      demonstrar a visibilidade de salas ociosas em mv_ocupacao_mensal.
-- ------------------------------------------------------------
WITH parametros AS (
    SELECT
        (NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE AS hoje_sp,
        (date_trunc('month', NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE - INTERVAL '1 month')::DATE AS mes_ocioso
),
usuarios AS (
    SELECT
        array_agg(id_usuario ORDER BY id_usuario) AS ids,
        count(*)::INT AS total
    FROM usuario
),
salas_peso AS (
    SELECT
        s.id_sala,
        s.codigo,
        CASE s.codigo
            WHEN 'LAB-01'   THEN 0.78
            WHEN 'LAB-02'   THEN 0.74
            WHEN 'LAB-03'   THEN 0.62
            WHEN 'LAB-04'   THEN 0.56
            WHEN 'LAB-05'   THEN 0.38
            WHEN 'SALA-101' THEN 0.60
            WHEN 'SALA-102' THEN 0.52
            WHEN 'SALA-103' THEN 0.42
            WHEN 'SALA-201' THEN 0.55
            WHEN 'SALA-202' THEN 0.40
            WHEN 'SALA-203' THEN 0.32
            WHEN 'SALA-301' THEN 0.22
            ELSE 0.40
        END AS prob_base
    FROM sala s
),
dias AS (
    SELECT
        gs::DATE AS dia,
        CASE WHEN EXTRACT(ISODOW FROM gs) <= 5 THEN 1.0 ELSE 0.25 END AS fator_dia,
        p.mes_ocioso
    FROM parametros p
    CROSS JOIN generate_series(p.hoje_sp - 395, p.hoje_sp - 6, INTERVAL '1 day') AS gs
),
slots AS (
    SELECT generate_series(8, 20, 2) AS hora_inicio
),
candidatos AS (
    SELECT
        sp.id_sala,
        sp.codigo,
        d.dia,
        sl.hora_inicio,
        CASE
            WHEN sp.codigo = 'SALA-301' AND date_trunc('month', d.dia)::DATE = d.mes_ocioso THEN 0.0
            ELSE sp.prob_base * d.fator_dia
        END AS prob_final
    FROM salas_peso sp
    CROSS JOIN dias d
    CROSS JOIN slots sl
)
INSERT INTO reserva (id_usuario, id_sala, data_inicio, data_fim, status, data_criacao)
SELECT
    u.ids[1 + floor(random() * u.total)::INT] AS id_usuario,
    c.id_sala,
    ((c.dia::TIMESTAMP + make_interval(hours => c.hora_inicio)) AT TIME ZONE 'America/Sao_Paulo') AS data_inicio,
    ((c.dia::TIMESTAMP + make_interval(hours => c.hora_inicio + 2)) AT TIME ZONE 'America/Sao_Paulo') AS data_fim,
    'ATIVA'::status_reserva AS status,
    (
        ((c.dia::TIMESTAMP + make_interval(hours => c.hora_inicio)) AT TIME ZONE 'America/Sao_Paulo')
        - make_interval(days => 1 + floor(random() * 10)::INT)
    ) AS data_criacao
FROM candidatos c
CROSS JOIN usuarios u
WHERE random() < c.prob_final;

-- ------------------------------------------------------------
-- 2. Cancelamento lógico de ~15% das reservas históricas
--    Dispara trg_auditoria_reserva para gerar logs reais de CANCELAMENTO
-- ------------------------------------------------------------
UPDATE reserva
SET status = 'CANCELADA'
WHERE data_inicio < NOW()
  AND status = 'ATIVA'
  AND random() < 0.15;

-- ------------------------------------------------------------
-- 3. Reservas futuras de demonstração (chamando criar_reserva)
--    - Deixa v_agenda_dia populada para os próximos dias
--    - Deixa ALU2026001 com exatamente 2 reservas ativas futuras
--      (pronto para testar o teto de 3 reservas de ALUNO e concorrência)
-- ------------------------------------------------------------
DO $$
DECLARE
    v_hoje DATE := (NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE;

    v_alu1  INT := (SELECT id_usuario FROM usuario WHERE matricula = 'ALU2026001');
    v_alu2  INT := (SELECT id_usuario FROM usuario WHERE matricula = 'ALU2026002');
    v_alu3  INT := (SELECT id_usuario FROM usuario WHERE matricula = 'ALU2026003');
    v_alu4  INT := (SELECT id_usuario FROM usuario WHERE matricula = 'ALU2026004');
    v_alu5  INT := (SELECT id_usuario FROM usuario WHERE matricula = 'ALU2026005');
    v_prof1 INT := (SELECT id_usuario FROM usuario WHERE matricula = 'PROF2026001');
    v_prof2 INT := (SELECT id_usuario FROM usuario WHERE matricula = 'PROF2026002');
    v_prof3 INT := (SELECT id_usuario FROM usuario WHERE matricula = 'PROF2026003');

    v_s101  INT := (SELECT id_sala FROM sala WHERE codigo = 'SALA-101');
    v_s102  INT := (SELECT id_sala FROM sala WHERE codigo = 'SALA-102');
    v_s201  INT := (SELECT id_sala FROM sala WHERE codigo = 'SALA-201');
    v_lab1  INT := (SELECT id_sala FROM sala WHERE codigo = 'LAB-01');
    v_lab2  INT := (SELECT id_sala FROM sala WHERE codigo = 'LAB-02');
    v_lab3  INT := (SELECT id_sala FROM sala WHERE codigo = 'LAB-03');
BEGIN
    -- Amanhã (D+1): agenda movimentada para demonstração da v_agenda_dia
    PERFORM criar_reserva(v_alu1,  v_s101, ((v_hoje + 1)::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo', ((v_hoje + 1)::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo', 20);
    PERFORM criar_reserva(v_alu2,  v_s101, ((v_hoje + 1)::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo', ((v_hoje + 1)::TIMESTAMP + INTERVAL '12 hours') AT TIME ZONE 'America/Sao_Paulo', 25);
    PERFORM criar_reserva(v_prof1, v_s101, ((v_hoje + 1)::TIMESTAMP + INTERVAL '14 hours') AT TIME ZONE 'America/Sao_Paulo', ((v_hoje + 1)::TIMESTAMP + INTERVAL '18 hours') AT TIME ZONE 'America/Sao_Paulo', 35);

    PERFORM criar_reserva(v_prof2, v_lab1, ((v_hoje + 1)::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo', ((v_hoje + 1)::TIMESTAMP + INTERVAL '12 hours') AT TIME ZONE 'America/Sao_Paulo', 28);
    PERFORM criar_reserva(v_alu3,  v_lab1, ((v_hoje + 1)::TIMESTAMP + INTERVAL '14 hours') AT TIME ZONE 'America/Sao_Paulo', ((v_hoje + 1)::TIMESTAMP + INTERVAL '16 hours') AT TIME ZONE 'America/Sao_Paulo', 15);
    PERFORM criar_reserva(v_alu4,  v_lab2, ((v_hoje + 1)::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo', ((v_hoje + 1)::TIMESTAMP + INTERVAL '12 hours') AT TIME ZONE 'America/Sao_Paulo', 18);

    -- D+2: 2ª reserva futura de ALU2026001 + outras reservas
    PERFORM criar_reserva(v_alu1,  v_lab1, ((v_hoje + 2)::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo', ((v_hoje + 2)::TIMESTAMP + INTERVAL '12 hours') AT TIME ZONE 'America/Sao_Paulo', 12);
    PERFORM criar_reserva(v_prof1, v_lab2, ((v_hoje + 2)::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo', ((v_hoje + 2)::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo', 26);
    PERFORM criar_reserva(v_prof3, v_s201, ((v_hoje + 2)::TIMESTAMP + INTERVAL '14 hours') AT TIME ZONE 'America/Sao_Paulo', ((v_hoje + 2)::TIMESTAMP + INTERVAL '16 hours') AT TIME ZONE 'America/Sao_Paulo', 45);
    PERFORM criar_reserva(v_alu5,  v_lab3, ((v_hoje + 2)::TIMESTAMP + INTERVAL '16 hours') AT TIME ZONE 'America/Sao_Paulo', ((v_hoje + 2)::TIMESTAMP + INTERVAL '18 hours') AT TIME ZONE 'America/Sao_Paulo', 20);

    -- D+3: mais agendamentos futuros
    PERFORM criar_reserva(v_prof2, v_s102, ((v_hoje + 3)::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo', ((v_hoje + 3)::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo', 30);
    PERFORM criar_reserva(v_alu2,  v_lab2, ((v_hoje + 3)::TIMESTAMP + INTERVAL '14 hours') AT TIME ZONE 'America/Sao_Paulo', ((v_hoje + 3)::TIMESTAMP + INTERVAL '16 hours') AT TIME ZONE 'America/Sao_Paulo', 22);
    PERFORM criar_reserva(v_prof3, v_lab3, ((v_hoje + 3)::TIMESTAMP + INTERVAL '18 hours') AT TIME ZONE 'America/Sao_Paulo', ((v_hoje + 3)::TIMESTAMP + INTERVAL '22 hours') AT TIME ZONE 'America/Sao_Paulo', 24);
    PERFORM criar_reserva(v_alu3,  v_s201, ((v_hoje + 4)::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo', ((v_hoje + 4)::TIMESTAMP + INTERVAL '12 hours') AT TIME ZONE 'America/Sao_Paulo', 30);
END $$;

COMMIT;

-- ------------------------------------------------------------
-- 4. Atualiza a Materialized View com toda a massa carregada
-- ------------------------------------------------------------
REFRESH MATERIALIZED VIEW mv_ocupacao_mensal;
