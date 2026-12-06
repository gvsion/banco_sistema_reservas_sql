-- ============================================================
-- indices.sql
-- Criação de 2 índices estratégicos de desempenho em reserva
-- (comparativo EXPLAIN ANALYZE antes e depois em docs/explain_analyze.md)
-- Pré-requisitos: schema.sql, seed_inicial.sql, seed_reservas.sql
-- ============================================================

-- 1. Índice B-tree composto por usuário e data de início decrescente:
--    - Elimina Seq Scan + Sort em v_reservas_usuario (histórico recente de um usuário)
--    - Acelera a contagem de reservas futuras na trigger trg_validar_regras_reserva
CREATE INDEX IF NOT EXISTS idx_reserva_usuario_inicio
    ON reserva (id_usuario, data_inicio DESC);

-- 2. Índice B-tree parcial sobre data_inicio apenas para reservas ATIVAS:
--    - Elimina Seq Scan em v_agenda_dia e consultas por janela de data (ex.: agenda de 1 dia)
--    - O predicado WHERE (status = 'ATIVA') reduz o tamanho do índice ignorando canceladas
CREATE INDEX IF NOT EXISTS idx_reserva_inicio_ativa
    ON reserva (data_inicio)
    WHERE (status = 'ATIVA');

-- Atualiza estatísticas do otimizador para refletir imediatamente os novos índices
ANALYZE reserva;
