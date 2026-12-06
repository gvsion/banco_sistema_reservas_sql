from __future__ import annotations

import threading
import time
from typing import Any

import psycopg2
import pytest


def _wait_until_locked(observer_conn, target_pid: int, timeout_s: float = 6.0) -> dict[str, Any]:
    """
    Aguarda até que o backend PostgreSQL `target_pid` apareça bloqueado
    em pg_stat_activity (state = 'active' e wait_event_type = 'Lock').
    """
    deadline = time.monotonic() + timeout_s
    last_row = None
    while time.monotonic() < deadline:
        with observer_conn.cursor() as cur:
            cur.execute(
                """
                SELECT pid, state, wait_event_type, wait_event
                FROM pg_stat_activity
                WHERE pid = %s
                """,
                (target_pid,),
            )
            last_row = cur.fetchone()
        if last_row and last_row[1] == "active" and last_row[2] == "Lock":
            return {
                "pid": last_row[0],
                "state": last_row[1],
                "wait_event_type": last_row[2],
                "wait_event": last_row[3],
            }
        time.sleep(0.05)
    raise AssertionError(
        f"Sessão B (pid={target_pid}) não entrou em espera de Lock dentro de {timeout_s}s. "
        f"Último estado observado: {last_row}"
    )


def _cleanup_reservas(connect_admin, reserva_ids: list[int]) -> None:
    if not reserva_ids:
        return
    conn = connect_admin(autocommit=True)
    try:
        with conn.cursor() as cur:
            cur.execute("DELETE FROM log_reserva WHERE id_reserva = ANY(%s);", (reserva_ids,))
            cur.execute("DELETE FROM reserva WHERE id_reserva = ANY(%s);", (reserva_ids,))
    finally:
        conn.close()


def _get_ids_via_views(conn, matricula: str, codigo_sala: str) -> tuple[int, int]:
    with conn.cursor() as cur:
        cur.execute(
            "SELECT id_usuario FROM v_reservas_usuario WHERE matricula = %s LIMIT 1;",
            (matricula,),
        )
        u_row = cur.fetchone()
        cur.execute(
            "SELECT id_sala FROM mv_ocupacao_mensal WHERE codigo_sala = %s LIMIT 1;",
            (codigo_sala,),
        )
        s_row = cur.fetchone()
    assert u_row is not None, f"Usuário {matricula} não encontrado via v_reservas_usuario"
    assert s_row is not None, f"Sala {codigo_sala} não encontrada via mv_ocupacao_mensal"
    return u_row[0], s_row[0]


def test_concorrencia_mesma_sala_commit_bloqueia_sessao_b(connect_app, connect_admin) -> None:
    """
    Seção 3.5 (Roteiro 1 — COMMIT):
    Duas sessões simultâneas autenticadas como app_reservas tentam reservar a mesma sala
    no mesmo horário. Sessão B fica bloqueada no índice GiST (sem_conflito); quando A faz
    COMMIT, B desbloqueia e falha com SQLSTATE 23P01 e mensagem amigável.
    """
    conn_a = connect_app(autocommit=False)
    conn_b = connect_app(autocommit=False)
    observer = connect_admin(autocommit=True)
    created_ids: list[int] = []

    try:
        u_a, sala_id = _get_ids_via_views(conn_a, "ALU2026007", "SALA-101")
        u_b, _ = _get_ids_via_views(conn_b, "ALU2026008", "SALA-101")
        conn_a.rollback()
        conn_b.rollback()

        pid_b = conn_b.get_backend_pid()

        # T1: Sessão A abre transação e cria reserva SEM dar COMMIT
        with conn_a.cursor() as cur_a:
            cur_a.execute(
                """
                SELECT criar_reserva(
                    %s, %s,
                    (((NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE + 120)::TIMESTAMP + INTERVAL '14 hours') AT TIME ZONE 'America/Sao_Paulo',
                    (((NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE + 120)::TIMESTAMP + INTERVAL '16 hours') AT TIME ZONE 'America/Sao_Paulo',
                    20
                );
                """,
                (u_a, sala_id),
            )
            res_a = cur_a.fetchone()[0]
            created_ids.append(res_a)

        # T2: Sessão B tenta reservar o mesmo horário em thread paralela
        result_b: dict[str, Any] = {"id": None, "error": None}

        def run_session_b() -> None:
            try:
                with conn_b.cursor() as cur_b:
                    cur_b.execute(
                        """
                        SELECT criar_reserva(
                            %s, %s,
                            (((NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE + 120)::TIMESTAMP + INTERVAL '14 hours') AT TIME ZONE 'America/Sao_Paulo',
                            (((NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE + 120)::TIMESTAMP + INTERVAL '16 hours') AT TIME ZONE 'America/Sao_Paulo',
                            15
                        );
                        """,
                        (u_b, sala_id),
                    )
                    result_b["id"] = cur_b.fetchone()[0]
            except Exception as exc:
                result_b["error"] = exc

        thread_b = threading.Thread(target=run_session_b, daemon=True)
        thread_b.start()

        # T3: Comprova em pg_stat_activity que Sessão B está efetivamente bloqueada em Lock
        lock_info = _wait_until_locked(observer, pid_b)
        assert lock_info["wait_event_type"] == "Lock"

        # T4: Sessão A confirma (COMMIT) -> B deve falhar imediatamente com 23P01
        conn_a.commit()
        thread_b.join(timeout=10)
        assert not thread_b.is_alive(), "Sessão B permaneceu travada após COMMIT da Sessão A."
        conn_b.rollback()

        err = result_b["error"]
        assert err is not None, "Sessão B deveria ter falhado com conflito de horário."
        assert isinstance(err, psycopg2.Error)
        assert err.pgcode == "23P01", f"Esperado SQLSTATE 23P01, obtido: {err.pgcode} ({err})"
        assert "Conflito de horário: a sala SALA-101 já está reservada nesse período." in str(err)

        # Verificação final: exatamente 1 reserva ativa em v_agenda_dia e 1 log CRIACAO
        with observer.cursor() as cur_obs:
            cur_obs.execute(
                """
                SELECT COUNT(*)
                FROM v_agenda_dia
                WHERE codigo_sala = 'SALA-101'
                  AND data_reserva = (NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE + 120
                  AND hora_inicio = '14:00';
                """
            )
            assert cur_obs.fetchone()[0] == 1

            cur_obs.execute(
                "SELECT COUNT(*) FROM log_reserva WHERE id_reserva = %s AND operacao = 'CRIACAO';",
                (res_a,),
            )
            assert cur_obs.fetchone()[0] == 1
    finally:
        for c in (conn_a, conn_b, observer):
            if not c.closed:
                try:
                    c.rollback()
                except Exception:
                    pass
                c.close()
        _cleanup_reservas(connect_admin, created_ids)


def test_concorrencia_mesma_sala_rollback_libera_sessao_b(connect_app, connect_admin) -> None:
    """
    Seção 3.5 (Roteiro 1 — variação ROLLBACK):
    Sessão A abre transação e reserva sala/horário; Sessão B bloqueia no GiST;
    quando A executa ROLLBACK, Sessão B desbloqueia e conclui a reserva com sucesso.
    """
    conn_a = connect_app(autocommit=False)
    conn_b = connect_app(autocommit=False)
    observer = connect_admin(autocommit=True)
    created_ids: list[int] = []

    try:
        u_a, sala_id = _get_ids_via_views(conn_a, "ALU2026009", "SALA-101")
        u_b, _ = _get_ids_via_views(conn_b, "ALU2026010", "SALA-101")
        conn_a.rollback()
        conn_b.rollback()

        pid_b = conn_b.get_backend_pid()

        with conn_a.cursor() as cur_a:
            cur_a.execute(
                """
                SELECT criar_reserva(
                    %s, %s,
                    (((NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE + 121)::TIMESTAMP + INTERVAL '14 hours') AT TIME ZONE 'America/Sao_Paulo',
                    (((NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE + 121)::TIMESTAMP + INTERVAL '16 hours') AT TIME ZONE 'America/Sao_Paulo',
                    15
                );
                """,
                (u_a, sala_id),
            )
            cur_a.fetchone()

        result_b: dict[str, Any] = {"id": None, "error": None}

        def run_session_b() -> None:
            try:
                with conn_b.cursor() as cur_b:
                    cur_b.execute(
                        """
                        SELECT criar_reserva(
                            %s, %s,
                            (((NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE + 121)::TIMESTAMP + INTERVAL '14 hours') AT TIME ZONE 'America/Sao_Paulo',
                            (((NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE + 121)::TIMESTAMP + INTERVAL '16 hours') AT TIME ZONE 'America/Sao_Paulo',
                            15
                        );
                        """,
                        (u_b, sala_id),
                    )
                    result_b["id"] = cur_b.fetchone()[0]
                    conn_b.commit()
            except Exception as exc:
                result_b["error"] = exc

        thread_b = threading.Thread(target=run_session_b, daemon=True)
        thread_b.start()

        _wait_until_locked(observer, pid_b)

        # Sessão A desiste (ROLLBACK) -> Sessão B deve conseguir concluir!
        conn_a.rollback()
        thread_b.join(timeout=10)
        assert not thread_b.is_alive()

        assert result_b["error"] is None, f"Sessão B deveria ter concluído após ROLLBACK de A: {result_b['error']}"
        assert result_b["id"] is not None
        created_ids.append(result_b["id"])

        with observer.cursor() as cur_obs:
            cur_obs.execute(
                "SELECT id_usuario, status FROM reserva WHERE id_reserva = %s;",
                (result_b["id"],),
            )
            row = cur_obs.fetchone()
            assert row == (u_b, "ATIVA")
    finally:
        for c in (conn_a, conn_b, observer):
            if not c.closed:
                try:
                    c.rollback()
                except Exception:
                    pass
                c.close()
        _cleanup_reservas(connect_admin, created_ids)


def test_concorrencia_sobreposicao_parcial_dia_inteiro(connect_app, connect_admin) -> None:
    """
    Sobreposição parcial concorrente:
    Sessão A reserva 14h-16h; Sessão B tenta reservar o dia inteiro (08h-22h) na mesma sala.
    Sessão B bloqueia e falha com 23P01 após COMMIT de A.
    """
    conn_a = connect_app(autocommit=False)
    conn_b = connect_app(autocommit=False)
    observer = connect_admin(autocommit=True)
    created_ids: list[int] = []

    try:
        u_a, sala_id = _get_ids_via_views(conn_a, "ALU2026011", "LAB-01")
        u_b, _ = _get_ids_via_views(conn_b, "ALU2026012", "LAB-01")
        conn_a.rollback()
        conn_b.rollback()

        pid_b = conn_b.get_backend_pid()

        with conn_a.cursor() as cur_a:
            cur_a.execute(
                """
                SELECT criar_reserva(
                    %s, %s,
                    (((NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE + 122)::TIMESTAMP + INTERVAL '14 hours') AT TIME ZONE 'America/Sao_Paulo',
                    (((NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE + 122)::TIMESTAMP + INTERVAL '16 hours') AT TIME ZONE 'America/Sao_Paulo',
                    10
                );
                """,
                (u_a, sala_id),
            )
            created_ids.append(cur_a.fetchone()[0])

        result_b: dict[str, Any] = {"error": None}

        def run_session_b() -> None:
            try:
                with conn_b.cursor() as cur_b:
                    cur_b.execute(
                        """
                        SELECT criar_reserva(
                            %s, %s,
                            (((NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE + 122)::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo',
                            (((NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE + 122)::TIMESTAMP + INTERVAL '22 hours') AT TIME ZONE 'America/Sao_Paulo',
                            10
                        );
                        """,
                        (u_b, sala_id),
                    )
            except Exception as exc:
                result_b["error"] = exc

        thread_b = threading.Thread(target=run_session_b, daemon=True)
        thread_b.start()

        _wait_until_locked(observer, pid_b)
        conn_a.commit()
        thread_b.join(timeout=10)
        assert not thread_b.is_alive()
        conn_b.rollback()

        err = result_b["error"]
        assert isinstance(err, psycopg2.Error)
        assert err.pgcode == "23P01"
        assert "LAB-01" in str(err)
    finally:
        for c in (conn_a, conn_b, observer):
            if not c.closed:
                try:
                    c.rollback()
                except Exception:
                    pass
                c.close()
        _cleanup_reservas(connect_admin, created_ids)


def test_concorrencia_limite_futuro_mesmo_usuario_salas_diferentes(connect_app, connect_admin) -> None:
    """
    Seção 3.5 (Roteiro 2 — FOR NO KEY UPDATE em usuario):
    Mesmo ALUNO já com 2 reservas futuras dispara 2 reservas simultâneas em SALAS DIFERENTES.
    O lock FOR NO KEY UPDATE serializa o mesmo usuário: A cria a 3ª reserva, enquanto B
    fica bloqueada e, após o COMMIT de A, falha com erro de limite atingido (máximo 3).
    """
    admin = connect_admin(autocommit=True)
    conn_a = connect_app(autocommit=False)
    conn_b = connect_app(autocommit=False)
    created_ids: list[int] = []
    temp_user_id: int | None = None

    try:
        # Cria um ALUNO dedicado com exatamente 2 reservas futuras
        with admin.cursor() as cur:
            cur.execute(
                """
                INSERT INTO usuario (nome, email, matricula, tipo)
                VALUES ('Aluno Concorrencia', 'conc.alu@teste.edu.br', 'TCONC_ALU', 'ALUNO')
                RETURNING id_usuario;
                """
            )
            temp_user_id = cur.fetchone()[0]

            cur.execute("SELECT id_sala FROM sala WHERE codigo = 'SALA-102';")
            s102 = cur.fetchone()[0]
            cur.execute("SELECT id_sala FROM sala WHERE codigo = 'SALA-103';")
            s103 = cur.fetchone()[0]

            for offset in (125, 126):
                cur.execute(
                    """
                    SELECT criar_reserva(
                        %s, %s,
                        (((NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE + %s)::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo',
                        (((NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE + %s)::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo',
                        5
                    );
                    """,
                    (temp_user_id, s102, offset, offset),
                )
                created_ids.append(cur.fetchone()[0])

        pid_b = conn_b.get_backend_pid()

        # Sessão A reserva SALA-102 (3ª reserva futura) sem COMMIT -> segura FOR NO KEY UPDATE em usuario
        with conn_a.cursor() as cur_a:
            cur_a.execute(
                """
                SELECT criar_reserva(
                    %s, %s,
                    (((NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE + 127)::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo',
                    (((NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE + 127)::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo',
                    5
                );
                """,
                (temp_user_id, s102),
            )
            created_ids.append(cur_a.fetchone()[0])

        # Sessão B tenta reservar OUTRA sala (SALA-103) simultaneamente para o mesmo aluno
        result_b: dict[str, Any] = {"id": None, "error": None}

        def run_session_b() -> None:
            try:
                with conn_b.cursor() as cur_b:
                    cur_b.execute(
                        """
                        SELECT criar_reserva(
                            %s, %s,
                            (((NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE + 127)::TIMESTAMP + INTERVAL '08 hours') AT TIME ZONE 'America/Sao_Paulo',
                            (((NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE + 127)::TIMESTAMP + INTERVAL '10 hours') AT TIME ZONE 'America/Sao_Paulo',
                            5
                        );
                        """,
                        (temp_user_id, s103),
                    )
                    result_b["id"] = cur_b.fetchone()[0]
            except Exception as exc:
                result_b["error"] = exc

        thread_b = threading.Thread(target=run_session_b, daemon=True)
        thread_b.start()

        # Comprova que B está aguardando o lock na linha do usuário
        _wait_until_locked(admin, pid_b)

        # A confirma -> B desbloqueia, enxerga 3 reservas futuras e deve falhar
        conn_a.commit()
        thread_b.join(timeout=10)
        assert not thread_b.is_alive()
        conn_b.rollback()

        if result_b["id"] is not None:
            created_ids.append(result_b["id"])

        err = result_b["error"]
        assert err is not None, "Sessão B deveria ter falhado ao ultrapassar o limite de 3 reservas futuras."
        assert "Limite atingido: ALUNO pode ter no máximo 3 reservas ativas futuras." in str(err)

        # Confirma que o aluno terminou com exatamente 3 reservas ativas futuras (nunca 4)
        with admin.cursor() as cur:
            cur.execute(
                """
                SELECT COUNT(*)
                FROM reserva
                WHERE id_usuario = %s AND status = 'ATIVA' AND data_inicio > NOW();
                """,
                (temp_user_id,),
            )
            assert cur.fetchone()[0] == 3
    finally:
        for c in (conn_a, conn_b):
            if not c.closed:
                try:
                    c.rollback()
                except Exception:
                    pass
                c.close()
        _cleanup_reservas(connect_admin, created_ids)
        if temp_user_id is not None:
            with admin.cursor() as cur:
                cur.execute("DELETE FROM usuario WHERE id_usuario = %s;", (temp_user_id,))
        if not admin.closed:
            admin.close()
