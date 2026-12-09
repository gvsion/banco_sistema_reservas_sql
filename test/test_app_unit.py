from __future__ import annotations

import re
from contextlib import contextmanager
from datetime import date
from decimal import Decimal
from types import SimpleNamespace
from typing import Any

import psycopg2
import pytest
from fastapi.testclient import TestClient

import app.db as app_db
import app.main as app_main
from app.main import app


TABELAS_PROIBIDAS_REGEX = re.compile(
    r"\b(?:FROM|INTO|UPDATE|JOIN)\s+(?:public\.)?(?:usuario|sala|recurso|sala_recurso|reserva|log_reserva)\b",
    re.IGNORECASE,
)


class CursorEspiao:
    """Simula RealDictCursor registrando o SQL puro e parâmetros enviados pela API."""

    def __init__(self, respostas: list[Any], historico: list[tuple[str, tuple[Any, ...]]]) -> None:
        self._respostas = respostas
        self._historico = historico
        self._atual: Any = None
        self.description: tuple[Any, ...] | None = None

    def __enter__(self) -> "CursorEspiao":
        return self

    def __exit__(self, exc_type, exc, tb) -> None:
        return None

    def execute(self, sql: str, params: tuple[Any, ...] = ()) -> None:
        # Garante que nenhuma rota jamais acesse diretamente as 6 tabelas base
        assert not TABELAS_PROIBIDAS_REGEX.search(sql), (
            f"Violação de segurança da casca: SQL acessou tabela base diretamente:\n{sql}"
        )
        self._historico.append((sql, tuple(params)))
        proximo = self._respostas.pop(0) if self._respostas else []
        if isinstance(proximo, Exception):
            raise proximo
        self._atual = proximo
        self.description = (("col",),) if proximo is not None else None

    def fetchone(self) -> Any:
        if isinstance(self._atual, list):
            return self._atual[0] if self._atual else None
        return self._atual

    def fetchall(self) -> list[Any]:
        if isinstance(self._atual, list):
            return self._atual
        return [self._atual] if self._atual is not None else []


class ConexaoEspia:
    def __init__(self, respostas: list[Any], historico: list[tuple[str, tuple[Any, ...]]]) -> None:
        self._respostas = respostas
        self._historico = historico
        self.closed = False

    def cursor(self, cursor_factory=None) -> CursorEspiao:
        return CursorEspiao(self._respostas, self._historico)


def _instalar_mock_conexao(monkeypatch: pytest.MonkeyPatch, respostas: list[Any]):
    historico: list[tuple[str, tuple[Any, ...]]] = []
    cfg_fake = {
        "host": "127.0.0.1",
        "port": 5432,
        "dbname": "sistema_reservas",
        "user": "app_reservas",
        "password": "app_reservas_123",
    }

    @contextmanager
    def _fake_abrir_conexao():
        yield ConexaoEspia(respostas, historico), cfg_fake

    monkeypatch.setattr(app_db, "get_db_settings", lambda: cfg_fake)
    monkeypatch.setattr(app_main, "get_db_settings", lambda: cfg_fake)
    monkeypatch.setattr(app_db, "abrir_conexao", _fake_abrir_conexao)
    monkeypatch.setattr(app_main, "abrir_conexao", _fake_abrir_conexao)
    return historico


def _criar_erro_pg(mensagem: str, sqlstate: str, cls=psycopg2.DatabaseError) -> psycopg2.Error:
    class FakePgError(cls):  # type: ignore[misc, valid-type]
        pgcode = sqlstate
        diag = SimpleNamespace(message_primary=mensagem)

    return FakePgError(f"ERROR:  {mensagem}")


def test_frontend_estatico_completo() -> None:
    client = TestClient(app)
    r_index = client.get("/")
    assert r_index.status_code == 200
    assert "Sistema de Reserva de Salas e Laboratórios" in r_index.text
    assert "tab-agenda" in r_index.text
    assert "tab-criar" in r_index.text
    assert "tab-cancelar" in r_index.text
    assert "tab-ocupacao" in r_index.text
    assert "Apoio à Avaliação Oral" not in r_index.text
    assert "Testar Regras de Negócio" not in r_index.text
    assert "Console SQL" in r_index.text

    assert client.get("/static/css/styles.css").status_code == 200
    assert client.get("/static/js/api.js").status_code == 200
    assert client.get("/static/js/app.js").status_code == 200


def test_todas_as_rotas_usam_apenas_views_e_functions_permitidas(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    respostas = [
        # 1. GET /api/health
        {
            "role_atual": "app_reservas",
            "sessao_usuario": "app_reservas",
            "database_atual": "sistema_reservas",
            "hoje_sp": date(2026, 12, 7),
        },
        # 2. GET /api/catalogo (salas, usuarios, meses, hoje_sp)
        [{"id_sala": 1, "codigo_sala": "SALA-101", "tipo_sala": "SALA", "capacidade": 40}],
        [
            {
                "id_usuario": 1,
                "nome_usuario": "Ana Beatriz Costa",
                "matricula": "ALU2026001",
                "email": "ana@instituicao.edu.br",
                "tipo_usuario": "ALUNO",
            }
        ],
        [{"mes": "2026-11"}],
        {"hoje_sp": date(2026, 12, 7)},
        # 3. GET /api/agenda
        [
            {
                "id_reserva": 101,
                "id_sala": 1,
                "codigo_sala": "SALA-101",
                "tipo_sala": "SALA",
                "capacidade": 40,
                "data_reserva": date(2026, 12, 8),
                "hora_inicio": "08:00",
                "hora_fim": "10:00",
                "duracao_horas": 2,
                "id_usuario": 1,
                "nome_usuario": "Ana Beatriz Costa",
                "tipo_usuario": "ALUNO",
            }
        ],
        # 4. POST /api/reservas
        {"id_reserva": 555},
        # 5. GET /api/usuarios/1/reservas (lista + resumo)
        [{"id_reserva": 555, "status": "ATIVA", "codigo_sala": "SALA-101"}],
        {"ativas_futuras": 3, "total_ativas": 10, "total_canceladas": 2},
        # 6. POST /api/reservas/555/cancelar
        {"cancelar_reserva": None},
        # 7. GET /api/ocupacao
        [
            {
                "id_sala": 1,
                "codigo_sala": "SALA-101",
                "tipo_sala": "SALA",
                "capacidade": 40,
                "mes": "2026-11",
                "total_reservas": 120,
                "horas_ocupadas": Decimal("240.00"),
                "horas_disponiveis": Decimal("420.00"),
                "taxa_ocupacao_pct": Decimal("57.14"),
            }
        ],
        # 8. GET /api/ocupacao/tempo-real
        {"taxa_ocupacao_pct": Decimal("57.14")},
    ]

    historico = _instalar_mock_conexao(monkeypatch, respostas)
    client = TestClient(app)

    assert client.get("/api/health").status_code == 200
    assert client.get("/api/catalogo").status_code == 200

    r_ag = client.get("/api/agenda", params={"id_sala": 1, "data": "2026-12-08"})
    assert r_ag.status_code == 200
    assert "FROM v_agenda_dia" in r_ag.json()["meta_sql"]["comando_sql"]

    r_cr = client.post(
        "/api/reservas",
        json={
            "id_usuario": 1,
            "id_sala": 1,
            "data_inicio": "2026-12-20 09:15",
            "data_fim": "2026-12-20 11:00",
            "qtd_pessoas": 999,  # Não deve ser bloqueado na aplicação!
        },
    )
    assert r_cr.status_code == 201
    assert r_cr.json()["dados"]["id_reserva"] == 555
    assert "SELECT criar_reserva(" in r_cr.json()["meta_sql"]["comando_sql"]

    r_usr = client.get("/api/usuarios/1/reservas", params={"filtro": "futuras_ativas"})
    assert r_usr.status_code == 200
    assert "FROM v_reservas_usuario" in r_usr.json()["meta_sql"]["comando_sql"]

    r_can = client.post("/api/reservas/555/cancelar", json={"id_usuario": 1})
    assert r_can.status_code == 200
    assert "SELECT cancelar_reserva(" in r_can.json()["meta_sql"]["comando_sql"]

    r_occ = client.get("/api/ocupacao", params={"mes": "2026-11"})
    assert r_occ.status_code == 200
    assert r_occ.json()["dados"][0]["taxa_ocupacao_pct"] == 57.14
    assert "FROM mv_ocupacao_mensal" in r_occ.json()["meta_sql"]["comando_sql"]

    r_rt = client.get("/api/ocupacao/tempo-real", params={"id_sala": 1, "mes": "2026-11"})
    assert r_rt.status_code == 200
    assert r_rt.json()["dados"]["taxa_ocupacao_pct"] == 57.14
    assert "SELECT taxa_ocupacao(" in r_rt.json()["meta_sql"]["comando_sql"]

    assert len(historico) == 12


@pytest.mark.parametrize(
    ("mensagem_pg", "sqlstate", "cls_erro", "http_esperado"),
    [
        (
            "Conflito de horário: a sala SALA-101 já está reservada nesse período.",
            "23P01",
            psycopg2.IntegrityError,
            409,
        ),
        (
            "Limite atingido: ALUNO pode ter no máximo 3 reservas ativas futuras.",
            "P0001",
            psycopg2.InternalError,
            400,
        ),
        (
            "permissão negada para a tabela reserva",
            "42501",
            psycopg2.ProgrammingError,
            403,
        ),
    ],
)
def test_mapeamento_fiel_de_raise_exception_e_sqlstate(
    monkeypatch: pytest.MonkeyPatch,
    mensagem_pg: str,
    sqlstate: str,
    cls_erro,
    http_esperado: int,
) -> None:
    erro = _criar_erro_pg(mensagem_pg, sqlstate, cls=cls_erro)
    _instalar_mock_conexao(monkeypatch, [erro])
    client = TestClient(app)

    resp = client.post(
        "/api/reservas",
        json={
            "id_usuario": 1,
            "id_sala": 1,
            "data_inicio": "2026-12-08 08:00",
            "data_fim": "2026-12-08 10:00",
            "qtd_pessoas": 20,
        },
    )
    assert resp.status_code == http_esperado
    corpo = resp.json()
    assert corpo["origem"] == "PostgreSQL"
    assert corpo["sqlstate"] == sqlstate
    assert corpo["erro"] == mensagem_pg
    assert corpo["meta_sql"]["sucesso"] is False
    assert corpo["meta_sql"]["sqlstate"] == sqlstate


def test_operational_error_vazio_windows_retorna_diagnostico_claro(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    def _falhar_conexao(*args, **kwargs):
        raise psycopg2.OperationalError()

    monkeypatch.setattr(psycopg2, "connect", _falhar_conexao)
    client = TestClient(app)
    resp = client.get("/api/health")
    assert resp.status_code == 503
    corpo = resp.json()
    assert corpo["sqlstate"] == "08006"
    assert "app_reservas" in corpo["erro"]
    assert "APP_PGDATABASE" in corpo["erro"]
