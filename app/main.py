from __future__ import annotations

import time
from pathlib import Path
from typing import Any

import psycopg2
from fastapi import Body, FastAPI, Query, Request
from fastapi.responses import FileResponse, JSONResponse
from fastapi.staticfiles import StaticFiles
from psycopg2.extras import RealDictCursor

from app.config import get_db_settings
from app.db import (
    DatabaseExecutionError,
    abrir_conexao,
    executar_sql,
    extrair_erro_postgres,
    formatar_sql,
    normalizar_valor,
)
from app.schemas import CancelarReservaRequest, CriarReservaRequest


STATIC_DIR = Path(__file__).resolve().parent / "static"

app = FastAPI(
    title="Sistema de Reserva de Salas e Laboratórios",
    description=(
        "Aplicação casca sem ORM: toda regra de negócio, integridade, auditoria "
        "e segurança é executada no PostgreSQL sob a role restrita app_reservas."
    ),
    version="1.0.0",
)


@app.exception_handler(DatabaseExecutionError)
async def tratar_erro_postgres(_: Request, exc: DatabaseExecutionError) -> JSONResponse:
    """Repassa integralmente ao frontend a mensagem do RAISE EXCEPTION e o SQLSTATE."""
    return JSONResponse(
        status_code=exc.status_code,
        content={
            "erro": exc.message,
            "sqlstate": exc.sqlstate,
            "origem": "PostgreSQL",
            "meta_sql": exc.meta_sql,
        },
    )


# ============================================================
# Rotas Auxiliares de Sessão e Catálogo (100% via Views)
# ============================================================


@app.get("/api/health")
def verificar_conexao() -> dict[str, Any]:
    """Confirma a conexão ativa com o PostgreSQL e a identidade `app_reservas`."""
    cfg = get_db_settings()
    dados, meta_sql = executar_sql(
        """
        SELECT
            current_user AS role_atual,
            session_user AS sessao_usuario,
            current_database() AS database_atual,
            (NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE AS hoje_sp;
        """,
        operacao="Verificar sessão PostgreSQL",
        objeto_banco="Sessão (current_user / current_database)",
        apenas_um=True,
    )
    dados["host"] = cfg["host"]
    dados["port"] = cfg["port"]
    return {"dados": dados, "meta_sql": meta_sql}


@app.get("/api/catalogo")
def carregar_catalogo() -> dict[str, Any]:
    """
    Obtém salas, usuários e meses exclusivamente pelas views permitidas à role
    `app_reservas` (`mv_ocupacao_mensal` e `v_reservas_usuario`), sem ler tabelas base.
    """
    cfg = get_db_settings()
    sql_salas = formatar_sql(
        """
        SELECT DISTINCT
            id_sala,
            codigo_sala,
            tipo_sala,
            capacidade
        FROM mv_ocupacao_mensal
        ORDER BY codigo_sala;
        """
    )
    sql_usuarios = formatar_sql(
        """
        SELECT DISTINCT
            id_usuario,
            nome_usuario,
            matricula,
            email,
            tipo_usuario
        FROM v_reservas_usuario
        ORDER BY tipo_usuario DESC, nome_usuario;
        """
    )
    sql_meses = formatar_sql(
        """
        SELECT DISTINCT mes
        FROM mv_ocupacao_mensal
        ORDER BY mes DESC;
        """
    )
    sql_hoje = "SELECT (NOW() AT TIME ZONE 'America/Sao_Paulo')::DATE AS hoje_sp;"
    sql_combinado = f"{sql_salas}\n\n{sql_usuarios}\n\n{sql_meses}"

    inicio = time.perf_counter()
    try:
        with abrir_conexao() as (conn, _):
            with conn.cursor(cursor_factory=RealDictCursor) as cur:
                cur.execute(sql_salas)
                salas = [dict(r) for r in cur.fetchall()]

                cur.execute(sql_usuarios)
                usuarios = [dict(r) for r in cur.fetchall()]

                cur.execute(sql_meses)
                meses = [r["mes"] for r in cur.fetchall()]

                cur.execute(sql_hoje)
                hoje_row = cur.fetchone()
                hoje_sp = hoje_row["hoje_sp"] if hoje_row else None

        duracao_ms = round((time.perf_counter() - inicio) * 1000, 2)
        meta_sql = {
            "operacao": "Carregar catálogo inicial via views",
            "objeto_banco": "VIEW v_reservas_usuario + MATVIEW mv_ocupacao_mensal",
            "role": str(cfg["user"]),
            "comando_sql": sql_combinado,
            "parametros": [],
            "duracao_ms": duracao_ms,
            "sucesso": True,
            "sqlstate": "00000",
        }
        return {
            "dados": normalizar_valor(
                {
                    "salas": salas,
                    "usuarios": usuarios,
                    "meses": meses,
                    "hoje_sp": hoje_sp,
                }
            ),
            "meta_sql": meta_sql,
        }
    except psycopg2.Error as exc:
        duracao_ms = round((time.perf_counter() - inicio) * 1000, 2)
        mensagem, sqlstate, status_code = extrair_erro_postgres(exc, cfg)
        raise DatabaseExecutionError(
            message=mensagem,
            sqlstate=sqlstate,
            status_code=status_code,
            meta_sql={
                "operacao": "Carregar catálogo inicial via views",
                "objeto_banco": "VIEW v_reservas_usuario + MATVIEW mv_ocupacao_mensal",
                "role": str(cfg["user"]),
                "comando_sql": sql_combinado,
                "parametros": [],
                "duracao_ms": duracao_ms,
                "sucesso": False,
                "sqlstate": sqlstate,
                "erro": mensagem,
            },
        ) from exc


# ============================================================
# Funcionalidade 1 — Listar a agenda de uma sala em um dia (VIEW)
# ============================================================


@app.get("/api/agenda")
def listar_agenda_dia(
    id_sala: int = Query(..., description="ID da sala ou laboratório"),
    data: str = Query(..., description="Data da agenda (YYYY-MM-DD)"),
) -> dict[str, Any]:
    """Consulta a view em tempo real `v_agenda_dia` para uma sala e uma data."""
    dados, meta_sql = executar_sql(
        """
        SELECT
            id_reserva,
            id_sala,
            codigo_sala,
            tipo_sala,
            capacidade,
            data_reserva,
            hora_inicio,
            hora_fim,
            duracao_horas,
            data_inicio,
            data_fim,
            id_usuario,
            nome_usuario,
            tipo_usuario
        FROM v_agenda_dia
        WHERE id_sala = %s
          AND data_reserva = %s::DATE
        ORDER BY data_inicio;
        """,
        (id_sala, data),
        operacao="1. Listar agenda da sala no dia",
        objeto_banco="VIEW v_agenda_dia",
    )
    return {"dados": dados, "meta_sql": meta_sql}


# ============================================================
# Funcionalidade 2 — Criar reserva (FUNCTION criar_reserva)
# ============================================================


@app.post("/api/reservas", status_code=201)
def criar_nova_reserva(payload: CriarReservaRequest) -> dict[str, Any]:
    """
    Repassa os parâmetros diretamente à function `criar_reserva(...)` no PostgreSQL.
    Nenhuma regra de negócio é pré-validada na aplicação.
    """
    linha, meta_sql = executar_sql(
        """
        SELECT criar_reserva(
            %s,
            %s,
            (NULLIF(BTRIM(%s), '')::TIMESTAMP AT TIME ZONE 'America/Sao_Paulo'),
            (NULLIF(BTRIM(%s), '')::TIMESTAMP AT TIME ZONE 'America/Sao_Paulo'),
            %s
        ) AS id_reserva;
        """,
        (
            payload.id_usuario,
            payload.id_sala,
            payload.data_inicio,
            payload.data_fim,
            payload.qtd_pessoas,
        ),
        operacao="2. Criar reserva",
        objeto_banco="FUNCTION criar_reserva(...)",
        apenas_um=True,
    )
    id_reserva = linha["id_reserva"]
    return {
        "dados": {
            "id_reserva": id_reserva,
            "mensagem": f"Reserva #{id_reserva} criada com sucesso.",
        },
        "meta_sql": meta_sql,
    }


# ============================================================
# Funcionalidade 3 — Cancelar reserva (FUNCTION cancelar_reserva + VIEW v_reservas_usuario)
# ============================================================


@app.get("/api/usuarios/{id_usuario}/reservas")
def listar_reservas_do_usuario(
    id_usuario: int,
    filtro: str = Query("futuras_ativas", description="futuras_ativas | ativas | canceladas | todas"),
    limite: int = Query(50, ge=1, le=200),
) -> dict[str, Any]:
    """Consulta a view `v_reservas_usuario` para apoiar visualização e cancelamento."""
    clausulas = ["id_usuario = %s"]
    if filtro == "futuras_ativas":
        clausulas.append("status = 'ATIVA'")
        clausulas.append("data_inicio > NOW()")
    elif filtro == "ativas":
        clausulas.append("status = 'ATIVA'")
    elif filtro == "canceladas":
        clausulas.append("status = 'CANCELADA'")

    where_sql = " AND ".join(clausulas)

    sql_lista = formatar_sql(
        f"""
        SELECT
            id_reserva,
            id_usuario,
            nome_usuario,
            matricula,
            email,
            tipo_usuario,
            id_sala,
            codigo_sala,
            tipo_sala,
            data_reserva,
            hora_inicio,
            hora_fim,
            duracao_horas,
            data_inicio,
            data_fim,
            status,
            data_criacao
        FROM v_reservas_usuario
        WHERE {where_sql}
        ORDER BY data_inicio DESC
        LIMIT %s;
        """
    )

    sql_resumo = formatar_sql(
        """
        SELECT
            COUNT(*) FILTER (WHERE status = 'ATIVA' AND data_inicio > NOW())::INTEGER AS ativas_futuras,
            COUNT(*) FILTER (WHERE status = 'ATIVA')::INTEGER AS total_ativas,
            COUNT(*) FILTER (WHERE status = 'CANCELADA')::INTEGER AS total_canceladas
        FROM v_reservas_usuario
        WHERE id_usuario = %s;
        """
    )

    cfg = get_db_settings()
    inicio = time.perf_counter()
    try:
        with abrir_conexao() as (conn, _):
            with conn.cursor(cursor_factory=RealDictCursor) as cur:
                cur.execute(sql_lista, (id_usuario, limite))
                reservas = [dict(r) for r in cur.fetchall()]

                cur.execute(sql_resumo, (id_usuario,))
                resumo = dict(cur.fetchone() or {})

        duracao_ms = round((time.perf_counter() - inicio) * 1000, 2)
        meta_sql = {
            "operacao": "Listar reservas do usuário",
            "objeto_banco": "VIEW v_reservas_usuario",
            "role": str(cfg["user"]),
            "comando_sql": sql_lista,
            "parametros": [id_usuario, limite],
            "duracao_ms": duracao_ms,
            "sucesso": True,
            "sqlstate": "00000",
        }
        return {
            "dados": normalizar_valor({"reservas": reservas, "resumo": resumo}),
            "meta_sql": meta_sql,
        }
    except psycopg2.Error as exc:
        duracao_ms = round((time.perf_counter() - inicio) * 1000, 2)
        mensagem, sqlstate, status_code = extrair_erro_postgres(exc, cfg)
        raise DatabaseExecutionError(
            message=mensagem,
            sqlstate=sqlstate,
            status_code=status_code,
            meta_sql={
                "operacao": "Listar reservas do usuário",
                "objeto_banco": "VIEW v_reservas_usuario",
                "role": str(cfg["user"]),
                "comando_sql": sql_lista,
                "parametros": [id_usuario, limite],
                "duracao_ms": duracao_ms,
                "sucesso": False,
                "sqlstate": sqlstate,
                "erro": mensagem,
            },
        ) from exc


@app.post("/api/reservas/{id_reserva}/cancelar")
def cancelar_reserva_existente(
    id_reserva: int,
    payload: CancelarReservaRequest = Body(default_factory=CancelarReservaRequest),
) -> dict[str, Any]:
    """
    Aciona a function `cancelar_reserva(p_id_reserva, p_id_usuario)` no PostgreSQL.
    Validações de existência, status, titularidade e término ocorrem no banco.
    """
    _, meta_sql = executar_sql(
        """
        SELECT cancelar_reserva(%s, %s);
        """,
        (id_reserva, payload.id_usuario),
        operacao="3. Cancelar reserva",
        objeto_banco="FUNCTION cancelar_reserva(...)",
        apenas_um=True,
    )
    return {
        "dados": {
            "id_reserva": id_reserva,
            "mensagem": f"Reserva #{id_reserva} cancelada com sucesso.",
        },
        "meta_sql": meta_sql,
    }


# ============================================================
# Funcionalidade 4 — Relatório de ocupação mensal (MV + FUNCTION taxa_ocupacao)
# ============================================================


@app.get("/api/ocupacao")
def relatorio_ocupacao_mensal(
    mes: str = Query(..., description="Mês de referência no formato YYYY-MM"),
    tipo_sala: str | None = Query(None, description="Filtro opcional: SALA ou LABORATORIO"),
) -> dict[str, Any]:
    """Consulta a materialized view `mv_ocupacao_mensal` para o mês selecionado."""
    if tipo_sala and tipo_sala in ("SALA", "LABORATORIO"):
        sql = """
            SELECT
                id_sala,
                codigo_sala,
                tipo_sala,
                capacidade,
                mes,
                total_reservas,
                horas_ocupadas,
                horas_disponiveis,
                taxa_ocupacao_pct
            FROM mv_ocupacao_mensal
            WHERE mes = %s
              AND tipo_sala = %s::tipo_sala
            ORDER BY taxa_ocupacao_pct DESC, codigo_sala;
        """
        params: tuple[Any, ...] = (mes, tipo_sala)
    else:
        sql = """
            SELECT
                id_sala,
                codigo_sala,
                tipo_sala,
                capacidade,
                mes,
                total_reservas,
                horas_ocupadas,
                horas_disponiveis,
                taxa_ocupacao_pct
            FROM mv_ocupacao_mensal
            WHERE mes = %s
            ORDER BY taxa_ocupacao_pct DESC, codigo_sala;
        """
        params = (mes,)

    dados, meta_sql = executar_sql(
        sql,
        params,
        operacao="4. Exibir relatório de ocupação mensal",
        objeto_banco="MATERIALIZED VIEW mv_ocupacao_mensal",
    )
    return {"dados": dados, "meta_sql": meta_sql}


@app.get("/api/ocupacao/tempo-real")
def consultar_taxa_ocupacao_tempo_real(
    id_sala: int = Query(..., description="ID da sala ou laboratório"),
    mes: str = Query(..., description="Mês de referência no formato YYYY-MM"),
) -> dict[str, Any]:
    """
    Executa a function escalar `taxa_ocupacao(p_id_sala, p_mes)` para comparar
    o cálculo em tempo real com o retrato armazenado em `mv_ocupacao_mensal`.
    """
    linha, meta_sql = executar_sql(
        """
        SELECT taxa_ocupacao(%s, %s) AS taxa_ocupacao_pct;
        """,
        (id_sala, mes),
        operacao="4b. Calcular taxa_ocupacao(id_sala, mes) em tempo real",
        objeto_banco="FUNCTION taxa_ocupacao(...)",
        apenas_um=True,
    )
    return {
        "dados": {
            "id_sala": id_sala,
            "mes": mes,
            "taxa_ocupacao_pct": linha["taxa_ocupacao_pct"],
        },
        "meta_sql": meta_sql,
    }


# ============================================================
# Entrega do Frontend Estático
# ============================================================

if STATIC_DIR.exists():
    app.mount("/static", StaticFiles(directory=str(STATIC_DIR)), name="static")


@app.get("/", include_in_schema=False)
def pagina_inicial() -> FileResponse:
    return FileResponse(
        STATIC_DIR / "index.html",
        headers={"Cache-Control": "no-cache, no-store, must-revalidate"},
    )
