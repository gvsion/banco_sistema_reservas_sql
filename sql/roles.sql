-- ============================================================
-- roles.sql
-- Role app_reservas com princípio do menor privilégio:
--   - EXECUTE apenas nas 3 functions públicas da aplicação
--   - SELECT apenas nas views e na materialized view
--   - ZERO acesso direto às tabelas e sequences
-- Pré-requisitos: schema.sql, trigger_regras.sql, trigger_auditoria.sql,
--                 functions.sql, views_reserva.sql
-- ============================================================

-- 1. Criação idempotente da role de login da aplicação
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'app_reservas') THEN
        CREATE ROLE app_reservas WITH LOGIN PASSWORD 'app_reservas_123';
    END IF;
END $$;

-- 2. Permissão de conexão no banco atual (independente do nome do database)
DO $$
BEGIN
    EXECUTE format('GRANT CONNECT ON DATABASE %I TO app_reservas', current_database());
END $$;

-- 3. Schema public: apenas USAGE para resolver nomes (sem CREATE)
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
REVOKE ALL ON SCHEMA public FROM app_reservas;
GRANT USAGE ON SCHEMA public TO app_reservas;

-- 4. Revogação explícita em tabelas e sequences (bloqueia acesso direto e herança via PUBLIC)
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM app_reservas;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM app_reservas;

-- 5. Revoga EXECUTE padrão herdado de PUBLIC em todas as funções do projeto
REVOKE ALL ON FUNCTION fn_validar_regras_reserva() FROM PUBLIC, app_reservas;
REVOKE ALL ON FUNCTION fn_auditoria_reserva() FROM PUBLIC, app_reservas;
REVOKE ALL ON FUNCTION criar_reserva(INTEGER, INTEGER, TIMESTAMPTZ, TIMESTAMPTZ, INTEGER) FROM PUBLIC, app_reservas;
REVOKE ALL ON FUNCTION cancelar_reserva(INTEGER, INTEGER) FROM PUBLIC, app_reservas;
REVOKE ALL ON FUNCTION taxa_ocupacao(INTEGER, VARCHAR) FROM PUBLIC, app_reservas;

-- 6. Concede EXECUTE apenas nas 3 functions públicas da aplicação
GRANT EXECUTE ON FUNCTION criar_reserva(INTEGER, INTEGER, TIMESTAMPTZ, TIMESTAMPTZ, INTEGER) TO app_reservas;
GRANT EXECUTE ON FUNCTION cancelar_reserva(INTEGER, INTEGER) TO app_reservas;
GRANT EXECUTE ON FUNCTION taxa_ocupacao(INTEGER, VARCHAR) TO app_reservas;

-- 7. Concede SELECT apenas nas views e na materialized view
GRANT SELECT ON v_agenda_dia TO app_reservas;
GRANT SELECT ON v_reservas_usuario TO app_reservas;
GRANT SELECT ON mv_ocupacao_mensal TO app_reservas;
