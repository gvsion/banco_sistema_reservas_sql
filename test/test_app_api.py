from __future__ import annotations

from datetime import date, timedelta

import pytest
from fastapi.testclient import TestClient

from app.main import app


def _limpar_reservas_criadas(connect_admin, ids_reservas: list[int]) -> None:
    """
    Remove registros criados via HTTP após cada teste para manter a massa
    original do seed intacta para os demais módulos da suíte pytest.
    """
    if not ids_reservas:
        return
    conn = connect_admin(autocommit=True)
    try:
        with conn.cursor() as cur:
            cur.execute("DELETE FROM log_reserva WHERE id_reserva = ANY(%s);", (ids_reservas,))
            cur.execute("DELETE FROM reserva WHERE id_reserva = ANY(%s);", (ids_reservas,))
    finally:
        conn.close()


@pytest.fixture
def api_client(db_config: dict, monkeypatch: pytest.MonkeyPatch) -> TestClient:
    """
    Aponta a aplicação FastAPI para o container PostgreSQL isolado da suíte,
    autenticando estritamente com a role `app_reservas`.
    """
    monkeypatch.setenv("APP_PGHOST", str(db_config["host"]))
    monkeypatch.setenv("APP_PGPORT", str(db_config["port"]))
    monkeypatch.setenv("APP_PGDATABASE", str(db_config["dbname"]))
    monkeypatch.setenv("APP_PGUSER", str(db_config["app_user"]))
    monkeypatch.setenv("APP_PGPASSWORD", str(db_config["app_password"]))
    return TestClient(app)


def test_entrega_frontend_estatico_e_health_app_reservas(api_client: TestClient) -> None:
    # 1. Página principal e assets estáticos
    resp_html = api_client.get("/")
    assert resp_html.status_code == 200
    assert "Sistema de Reserva de Salas e Laboratórios" in resp_html.text
    assert "tab-agenda" in resp_html.text
    assert "tab-criar" in resp_html.text
    assert "tab-cancelar" in resp_html.text
    assert "tab-ocupacao" in resp_html.text
    assert "Apoio à Avaliação Oral" not in resp_html.text
    assert "Testar Regras de Negócio" not in resp_html.text
    assert "Console SQL" in resp_html.text

    assert api_client.get("/static/css/styles.css").status_code == 200
    assert api_client.get("/static/js/app.js").status_code == 200
    assert api_client.get("/static/js/api.js").status_code == 200

    # 2. Healthcheck autenticando exclusivamente como app_reservas
    resp_health = api_client.get("/api/health")
    assert resp_health.status_code == 200
    corpo = resp_health.json()
    assert corpo["dados"]["role_atual"] == "app_reservas"
    assert corpo["dados"]["sessao_usuario"] == "app_reservas"
    assert corpo["meta_sql"]["role"] == "app_reservas"
    assert corpo["meta_sql"]["sucesso"] is True


def test_catalogo_via_views_sem_acesso_a_tabelas(api_client: TestClient) -> None:
    resp = api_client.get("/api/catalogo")
    assert resp.status_code == 200
    dados = resp.json()["dados"]

    assert len(dados["salas"]) >= 12
    assert len(dados["usuarios"]) >= 30
    assert len(dados["meses"]) >= 12
    assert dados["hoje_sp"] is not None

    tipos_usuario = {u["tipo_usuario"] for u in dados["usuarios"]}
    assert tipos_usuario == {"ALUNO", "PROFESSOR"}


def test_fluxo_completo_4_funcionalidades_via_http(
    api_client: TestClient, connect_admin
) -> None:
    criadas: list[int] = []
    try:
        cat = api_client.get("/api/catalogo").json()["dados"]
        hoje = date.fromisoformat(cat["hoje_sp"])
        amanha_iso = (hoje + timedelta(days=1)).isoformat()
        data_teste_iso = (hoje + timedelta(days=145)).isoformat()

        sala_101 = next(s for s in cat["salas"] if s["codigo_sala"] == "SALA-101")
        sala_202 = next(s for s in cat["salas"] if s["codigo_sala"] == "SALA-202")
        titular = next(u for u in cat["usuarios"] if u["matricula"] == "ALU2026015")
        outro_usuario = next(u for u in cat["usuarios"] if u["matricula"] == "ALU2026016")

        # Funcionalidade 1: agenda de SALA-101 amanhã (populada pelo seed_reservas.sql)
        ag_amanha = api_client.get(
            "/api/agenda", params={"id_sala": sala_101["id_sala"], "data": amanha_iso}
        )
        assert ag_amanha.status_code == 200
        assert len(ag_amanha.json()["dados"]) >= 3

        # Agenda livre antes da criação na data D+145
        ag_antes = api_client.get(
            "/api/agenda", params={"id_sala": sala_202["id_sala"], "data": data_teste_iso}
        )
        assert ag_antes.status_code == 200
        assert ag_antes.json()["dados"] == []

        # Funcionalidade 2: criar reserva via function criar_reserva(...)
        resp_criar = api_client.post(
            "/api/reservas",
            json={
                "id_usuario": titular["id_usuario"],
                "id_sala": sala_202["id_sala"],
                "data_inicio": f"{data_teste_iso} 10:00",
                "data_fim": f"{data_teste_iso} 12:00",
                "qtd_pessoas": 20,
            },
        )
        assert resp_criar.status_code == 201
        id_reserva = resp_criar.json()["dados"]["id_reserva"]
        assert isinstance(id_reserva, int) and id_reserva > 0
        criadas.append(id_reserva)

        # Verifica reflexo imediato em v_agenda_dia e v_reservas_usuario
        ag_depois = api_client.get(
            "/api/agenda", params={"id_sala": sala_202["id_sala"], "data": data_teste_iso}
        ).json()["dados"]
        assert len(ag_depois) == 1
        assert ag_depois[0]["id_reserva"] == id_reserva
        assert ag_depois[0]["hora_inicio"] == "10:00"
        assert ag_depois[0]["hora_fim"] == "12:00"

        res_user = api_client.get(
            f"/api/usuarios/{titular['id_usuario']}/reservas",
            params={"filtro": "futuras_ativas"},
        )
        assert res_user.status_code == 200
        ids_futuras = [r["id_reserva"] for r in res_user.json()["dados"]["reservas"]]
        assert id_reserva in ids_futuras

        # Funcionalidade 3: tentativa de cancelamento por não-titular deve ser barrada pelo banco
        resp_nao_titular = api_client.post(
            f"/api/reservas/{id_reserva}/cancelar",
            json={"id_usuario": outro_usuario["id_usuario"]},
        )
        assert resp_nao_titular.status_code == 400
        assert resp_nao_titular.json()["origem"] == "PostgreSQL"
        assert "Apenas o titular pode cancelar" in resp_nao_titular.json()["erro"]

        # Cancelamento válido pelo titular
        resp_cancel = api_client.post(
            f"/api/reservas/{id_reserva}/cancelar",
            json={"id_usuario": titular["id_usuario"]},
        )
        assert resp_cancel.status_code == 200

        # Deve sumir imediatamente de v_agenda_dia e constar como CANCELADA em v_reservas_usuario
        ag_pos_cancel = api_client.get(
            "/api/agenda", params={"id_sala": sala_202["id_sala"], "data": data_teste_iso}
        ).json()["dados"]
        assert ag_pos_cancel == []

        res_canceladas = api_client.get(
            f"/api/usuarios/{titular['id_usuario']}/reservas",
            params={"filtro": "canceladas"},
        ).json()["dados"]["reservas"]
        assert any(r["id_reserva"] == id_reserva and r["status"] == "CANCELADA" for r in res_canceladas)

        # Re-cancelar deve repassar erro do PostgreSQL
        resp_recancel = api_client.post(
            f"/api/reservas/{id_reserva}/cancelar",
            json={"id_usuario": titular["id_usuario"]},
        )
        assert resp_recancel.status_code == 400
        assert "já está cancelada" in resp_recancel.json()["erro"]

        # Funcionalidade 4: relatório mensal (mv_ocupacao_mensal) + function taxa_ocupacao
        primeiro_dia_mes_atual = hoje.replace(day=1)
        mes_fechado = (primeiro_dia_mes_atual - timedelta(days=1)).strftime("%Y-%m")

        resp_occ = api_client.get("/api/ocupacao", params={"mes": mes_fechado})
        assert resp_occ.status_code == 200
        linhas_occ = resp_occ.json()["dados"]
        assert len(linhas_occ) == 12

        s301_occ = next(r for r in linhas_occ if r["codigo_sala"] == "SALA-301")
        assert s301_occ["total_reservas"] == 0
        assert s301_occ["taxa_ocupacao_pct"] == 0.0

        resp_labs = api_client.get(
            "/api/ocupacao", params={"mes": mes_fechado, "tipo_sala": "LABORATORIO"}
        )
        assert resp_labs.status_code == 200
        assert all(r["tipo_sala"] == "LABORATORIO" for r in resp_labs.json()["dados"])

        amostra = linhas_occ[0]
        resp_rt = api_client.get(
            "/api/ocupacao/tempo-real",
            params={"id_sala": amostra["id_sala"], "mes": mes_fechado},
        )
        assert resp_rt.status_code == 200
        assert resp_rt.json()["dados"]["taxa_ocupacao_pct"] == amostra["taxa_ocupacao_pct"]
    finally:
        _limpar_reservas_criadas(connect_admin, criadas)


def test_repasse_fiel_de_regras_de_negocio_do_postgresql(
    api_client: TestClient, connect_admin
) -> None:
    """
    Comprova que a aplicação NÃO pré-valida regras de negócio em Python e repassa
    fielmente as exceções RAISE EXCEPTION e SQLSTATE do PostgreSQL.
    """
    criadas: list[int] = []
    try:
        cat = api_client.get("/api/catalogo").json()["dados"]
        hoje = date.fromisoformat(cat["hoje_sp"])
        amanha_iso = (hoje + timedelta(days=1)).isoformat()
        futuro_1 = (hoje + timedelta(days=146)).isoformat()
        futuro_2 = (hoje + timedelta(days=147)).isoformat()
        passado_iso = (hoje - timedelta(days=3)).isoformat()

        sala_101 = next(s for s in cat["salas"] if s["codigo_sala"] == "SALA-101")
        sala_103 = next(s for s in cat["salas"] if s["codigo_sala"] == "SALA-103")
        alu1 = next(u for u in cat["usuarios"] if u["matricula"] == "ALU2026001")
        alu17 = next(u for u in cat["usuarios"] if u["matricula"] == "ALU2026017")

        # 1. Conflito GiST (SQLSTATE 23P01 -> HTTP 409): SALA-101 amanhã 08:00-10:00 já ocupada no seed
        r_conflito = api_client.post(
            "/api/reservas",
            json={
                "id_usuario": alu17["id_usuario"],
                "id_sala": sala_101["id_sala"],
                "data_inicio": f"{amanha_iso} 08:00",
                "data_fim": f"{amanha_iso} 10:00",
                "qtd_pessoas": 10,
            },
        )
        assert r_conflito.status_code == 409
        assert r_conflito.json()["sqlstate"] == "23P01"
        assert "Conflito de horário" in r_conflito.json()["erro"]

        # 2. Capacidade excedida
        r_cap = api_client.post(
            "/api/reservas",
            json={
                "id_usuario": alu17["id_usuario"],
                "id_sala": sala_103["id_sala"],
                "data_inicio": f"{futuro_1} 10:00",
                "data_fim": f"{futuro_1} 12:00",
                "qtd_pessoas": 999,
            },
        )
        assert r_cap.status_code == 400
        assert "comporta no máximo" in r_cap.json()["erro"]

        # 3. Horário ímpar / quebrado
        r_impar = api_client.post(
            "/api/reservas",
            json={
                "id_usuario": alu17["id_usuario"],
                "id_sala": sala_103["id_sala"],
                "data_inicio": f"{futuro_1} 09:00",
                "data_fim": f"{futuro_1} 11:00",
                "qtd_pessoas": 10,
            },
        )
        assert r_impar.status_code == 400
        assert "hora par" in r_impar.json()["erro"]

        # 4. Fora do expediente (06:00-08:00)
        r_exp = api_client.post(
            "/api/reservas",
            json={
                "id_usuario": alu17["id_usuario"],
                "id_sala": sala_103["id_sala"],
                "data_inicio": f"{futuro_1} 06:00",
                "data_fim": f"{futuro_1} 08:00",
                "qtd_pessoas": 10,
            },
        )
        assert r_exp.status_code == 400
        assert "fora do expediente" in r_exp.json()["erro"].lower()

        # 5. Data no passado
        r_passado = api_client.post(
            "/api/reservas",
            json={
                "id_usuario": alu17["id_usuario"],
                "id_sala": sala_103["id_sala"],
                "data_inicio": f"{passado_iso} 10:00",
                "data_fim": f"{passado_iso} 12:00",
                "qtd_pessoas": 10,
            },
        )
        assert r_passado.status_code == 400
        assert "passado" in r_passado.json()["erro"].lower()

        # 6. Limite de 3 reservas ativas futuras para ALUNO (ALU2026001 já possui 2 no seed)
        r_terceira = api_client.post(
            "/api/reservas",
            json={
                "id_usuario": alu1["id_usuario"],
                "id_sala": sala_103["id_sala"],
                "data_inicio": f"{futuro_1} 14:00",
                "data_fim": f"{futuro_1} 16:00",
                "qtd_pessoas": 10,
            },
        )
        assert r_terceira.status_code == 201
        criadas.append(r_terceira.json()["dados"]["id_reserva"])

        r_quarta = api_client.post(
            "/api/reservas",
            json={
                "id_usuario": alu1["id_usuario"],
                "id_sala": sala_103["id_sala"],
                "data_inicio": f"{futuro_2} 14:00",
                "data_fim": f"{futuro_2} 16:00",
                "qtd_pessoas": 10,
            },
        )
        assert r_quarta.status_code == 400
        assert "Limite atingido: ALUNO pode ter no máximo 3 reservas ativas futuras." in r_quarta.json()["erro"]
    finally:
        _limpar_reservas_criadas(connect_admin, criadas)
