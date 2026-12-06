-- ============================================================
-- trigger_regras.sql
-- Trigger BEFORE INSERT OR UPDATE de regras de negócio em reserva
-- Pré-requisito: sql/schema.sql
-- ============================================================

CREATE OR REPLACE FUNCTION fn_validar_regras_reserva()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_tipo_usuario tipo_usuario;
    v_limite INTEGER;
    v_total_futuras INTEGER;
    v_inicio TIMESTAMP;
    v_fim TIMESTAMP;
    v_hora_inicio INTEGER;
    v_hora_fim INTEGER;
    v_duracao INTEGER;
BEGIN
    -- Reserva cancelada não pode mais ser alterada ou reativada
    IF TG_OP = 'UPDATE' AND OLD.status = 'CANCELADA' THEN
        RAISE EXCEPTION 'A reserva % já está cancelada e não pode ser alterada.', OLD.id_reserva;
    END IF;

    -- Campos obrigatórios
    IF NEW.id_usuario IS NULL OR NEW.id_sala IS NULL OR NEW.data_inicio IS NULL OR NEW.data_fim IS NULL THEN
        RAISE EXCEPTION 'Usuário, sala, início e fim da reserva são obrigatórios.';
    END IF;

    -- Se estiver apenas cancelando, impede mudança nos outros dados e libera sem revalidar limite
    IF TG_OP = 'UPDATE' AND OLD.status = 'ATIVA' AND NEW.status = 'CANCELADA' THEN
        IF NEW.id_usuario <> OLD.id_usuario
           OR NEW.id_sala <> OLD.id_sala
           OR NEW.data_inicio <> OLD.data_inicio
           OR NEW.data_fim <> OLD.data_fim THEN
            RAISE EXCEPTION 'Não é permitido alterar usuário, sala ou horários durante o cancelamento.';
        END IF;

        RETURN NEW;
    END IF;

    IF NEW.data_fim <= NEW.data_inicio THEN
        RAISE EXCEPTION 'O horário de término deve ser maior que o horário de início.';
    END IF;

    -- Converte para o horário de Brasília para validar dia e expediente
    v_inicio := NEW.data_inicio AT TIME ZONE 'America/Sao_Paulo';
    v_fim := NEW.data_fim AT TIME ZONE 'America/Sao_Paulo';

    IF v_inicio::DATE <> v_fim::DATE THEN
        RAISE EXCEPTION 'A reserva deve começar e terminar no mesmo dia.';
    END IF;

    IF EXTRACT(MINUTE FROM v_inicio) <> 0 OR EXTRACT(SECOND FROM v_inicio) <> 0
       OR EXTRACT(MINUTE FROM v_fim) <> 0 OR EXTRACT(SECOND FROM v_fim) <> 0 THEN
        RAISE EXCEPTION 'As reservas devem usar horas cheias (ex: 08:00, 10:00).';
    END IF;

    v_hora_inicio := EXTRACT(HOUR FROM v_inicio);
    v_hora_fim := EXTRACT(HOUR FROM v_fim);
    v_duracao := v_hora_fim - v_hora_inicio;

    IF v_hora_inicio < 8 OR v_hora_fim > 22 THEN
        RAISE EXCEPTION 'Horário fora do expediente (permitido das 08:00 às 22:00).';
    END IF;

    IF v_hora_inicio % 2 <> 0 OR v_duracao < 2 OR v_duracao > 14 OR v_duracao % 2 <> 0 THEN
        RAISE EXCEPTION 'Reservas devem começar em hora par (08h às 20h) e durar múltiplos de 2 horas.';
    END IF;

    -- Busca o perfil do usuário com lock de linha para evitar race condition na contagem
    SELECT tipo INTO v_tipo_usuario
    FROM usuario
    WHERE id_usuario = NEW.id_usuario
    FOR NO KEY UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Usuário % não encontrado.', NEW.id_usuario;
    END IF;

    -- Verifica limite de reservas ativas futuras por perfil (3 ALUNO / 5 PROFESSOR)
    IF NEW.status = 'ATIVA' AND NEW.data_inicio > NOW() THEN
        IF v_tipo_usuario = 'PROFESSOR' THEN
            v_limite := 5;
        ELSE
            v_limite := 3;
        END IF;

        SELECT COUNT(*) INTO v_total_futuras
        FROM reserva
        WHERE id_usuario = NEW.id_usuario
          AND status = 'ATIVA'
          AND data_inicio > NOW()
          AND (TG_OP = 'INSERT' OR id_reserva <> NEW.id_reserva);

        IF v_total_futuras >= v_limite THEN
            RAISE EXCEPTION 'Limite atingido: % pode ter no máximo % reservas ativas futuras.', v_tipo_usuario, v_limite;
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_validar_regras_reserva ON reserva;
CREATE TRIGGER trg_validar_regras_reserva
BEFORE INSERT OR UPDATE ON reserva
FOR EACH ROW
EXECUTE FUNCTION fn_validar_regras_reserva();
