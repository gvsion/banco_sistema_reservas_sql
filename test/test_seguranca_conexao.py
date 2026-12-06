from __future__ import annotations

import psycopg2
import pytest


def test_login_real_app_reservas_fluxo_4_funcionalidades(app_conn) -> None:
    """
    Seções 2 e 3.5:
    Valida uma conexão TCP real autenticada diretamente como `app_reservas`
    executando as 4 funcionalidades da aplicação (sem nenhum acesso direto às tabelas):
      1. Listar agenda de uma sala em um dia (v_agenda_dia)
      2. Criar reserva (criar_reserva)
      3. Cancelar reserva (cancelar_reserva)
      4. Exibir relatório de ocupação mensal (mv_ocupacao_mensal e taxa_ocupacao)
    """
    with app_conn.cursor() as cur:
        # Confirma identidade real da sessão autenticada
        cur.execute("SELECT current_user, session_user;")
        assert cur.fetchone() == ("app_reservas", "app_reservas")

        # Obtém usuário e sala exclusivamente pelas views permitidas
        cur.execute(
            "SELECT id_usuario FROM v_reservas_usuario WHERE matricula = 'ALU2026013' LIMIT 1;"
        )
        id_usuario = cur.fetchone()[0]

        cur.execute(
            "SELECT id_sala FROM mv_ocupacao_mensal WHERE codigo_sala = 'SALA-202' LIMIT 1;"
        )
        id_sala = cur.fetchone()[0]

        # 1. Listar agenda do dia antes da criação (v_agenda_dia)
        cur.execute(
            """
            SELECT COUNT(*)
            FROM v_agenda_dia
            WHERE codigo_sala = 'SALA-202'
              AND data_reserva = (NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE + 130;
            """
        )
        assert cur.fetchone()[0] == 0

        # 2. Criar reserva via function criar_reserva(...)
        cur.execute(
            """
            SELECT criar_reserva(
                %s, %s,
                (((NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE + 130)::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo',
                (((NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE + 130)::TIMESTAMP + INTERVAL '12 hours') AT TIME ZONE 'America/Sao_Paulo',
                30
            );
            """,
            (id_usuario, id_sala),
        )
        id_reserva = cur.fetchone()[0]
        assert isinstance(id_reserva, int) and id_reserva > 0

        # Confirma presença imediata em v_agenda_dia (Funcionalidade 1) e v_reservas_usuario
        cur.execute(
            """
            SELECT hora_inicio, hora_fim, duracao_horas
            FROM v_agenda_dia
            WHERE id_reserva = %s;
            """,
            (id_reserva,),
        )
        assert cur.fetchone() == ("10:00", "12:00", 2)

        cur.execute(
            "SELECT status FROM v_reservas_usuario WHERE id_reserva = %s;",
            (id_reserva,),
        )
        assert cur.fetchone() == ("ATIVA",)

        # 3. Cancelar reserva via function cancelar_reserva(...)
        cur.execute("SELECT cancelar_reserva(%s, %s);", (id_reserva, id_usuario))

        cur.execute("SELECT COUNT(*) FROM v_agenda_dia WHERE id_reserva = %s;", (id_reserva,))
        assert cur.fetchone()[0] == 0

        cur.execute(
            "SELECT status FROM v_reservas_usuario WHERE id_reserva = %s;",
            (id_reserva,),
        )
        assert cur.fetchone() == ("CANCELADA",)

        # 4. Consultar relatório mensal via mv_ocupacao_mensal e taxa_ocupacao(sala, mes)
        cur.execute(
            """
            SELECT mes, taxa_ocupacao_pct
            FROM mv_ocupacao_mensal
            WHERE id_sala = %s
            ORDER BY mes DESC
            LIMIT 1;
            """,
            (id_sala,),
        )
        mes, taxa_mv = cur.fetchone()

        cur.execute("SELECT taxa_ocupacao(%s, %s);", (id_sala, mes))
        taxa_fn = cur.fetchone()[0]
        assert taxa_mv == taxa_fn


@pytest.mark.parametrize(
    "sql_proibido",
    [
        "SELECT * FROM usuario LIMIT 1;",
        "SELECT * FROM sala LIMIT 1;",
        "SELECT * FROM recurso LIMIT 1;",
        "SELECT * FROM sala_recurso LIMIT 1;",
        "SELECT * FROM reserva LIMIT 1;",
        "SELECT * FROM log_reserva LIMIT 1;",
        "DELETE FROM reserva WHERE FALSE;",
        "UPDATE reserva SET status = 'CANCELADA' WHERE FALSE;",
        "REFRESH MATERIALIZED VIEW mv_ocupacao_mensal;",
    ],
)
def test_login_real_app_reservas_bloqueia_acesso_direto(app_conn, sql_proibido: str) -> None:
    """
    Garante na conexão TCP real de `app_reservas` que qualquer acesso direto às
    tabelas base ou REFRESH da MV é bloqueado com SQLSTATE 42501 (insufficient_privilege).
    """
    with app_conn.cursor() as cur:
        with pytest.raises(psycopg2.errors.InsufficientPrivilege) as exc_info:
            cur.execute(sql_proibido)
        assert exc_info.value.pgcode == "42501"
    app_conn.rollback()
