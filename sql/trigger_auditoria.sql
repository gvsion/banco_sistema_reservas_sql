-- ============================================================
-- trigger_auditoria.sql
-- Trigger AFTER INSERT OR UPDATE para auditoria em log_reserva
-- Pré-requisito: sql/schema.sql
-- ============================================================

CREATE OR REPLACE FUNCTION fn_auditoria_reserva()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_operacao operacao_log;
    v_descricao TEXT;
BEGIN
    IF TG_OP = 'INSERT' THEN
        v_operacao := 'CRIACAO';
        v_descricao := format(
            'Reserva criada: usuario=%s, sala=%s, inicio=%s, fim=%s',
            NEW.id_usuario, NEW.id_sala,
            to_char(NEW.data_inicio AT TIME ZONE 'America/Sao_Paulo', 'DD/MM/YYYY HH24:MI'),
            to_char(NEW.data_fim AT TIME ZONE 'America/Sao_Paulo', 'DD/MM/YYYY HH24:MI')
        );

    ELSIF TG_OP = 'UPDATE' THEN
        -- Ignora se nenhum dado relevante mudou
        IF OLD.id_usuario = NEW.id_usuario
           AND OLD.id_sala = NEW.id_sala
           AND OLD.data_inicio = NEW.data_inicio
           AND OLD.data_fim = NEW.data_fim
           AND OLD.status = NEW.status THEN
            RETURN NEW;
        END IF;

        IF OLD.status = 'ATIVA' AND NEW.status = 'CANCELADA' THEN
            v_operacao := 'CANCELAMENTO';
            v_descricao := format(
                'Reserva cancelada: usuario=%s, sala=%s',
                NEW.id_usuario, NEW.id_sala
            );
        ELSE
            v_operacao := 'ALTERACAO';
            v_descricao := format(
                'Reserva alterada: usuario %s -> %s, sala %s -> %s, inicio %s -> %s, fim %s -> %s',
                OLD.id_usuario, NEW.id_usuario,
                OLD.id_sala, NEW.id_sala,
                to_char(OLD.data_inicio AT TIME ZONE 'America/Sao_Paulo', 'DD/MM/YYYY HH24:MI'),
                to_char(NEW.data_inicio AT TIME ZONE 'America/Sao_Paulo', 'DD/MM/YYYY HH24:MI'),
                to_char(OLD.data_fim AT TIME ZONE 'America/Sao_Paulo', 'DD/MM/YYYY HH24:MI'),
                to_char(NEW.data_fim AT TIME ZONE 'America/Sao_Paulo', 'DD/MM/YYYY HH24:MI')
            );
        END IF;
    END IF;

    INSERT INTO log_reserva (id_reserva, operacao, descricao)
    VALUES (NEW.id_reserva, v_operacao, v_descricao);

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_auditoria_reserva ON reserva;
CREATE TRIGGER trg_auditoria_reserva
AFTER INSERT OR UPDATE ON reserva
FOR EACH ROW
EXECUTE FUNCTION fn_auditoria_reserva();
