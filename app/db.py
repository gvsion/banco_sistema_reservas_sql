from __future__ import annotations

import textwrap
import time
from contextlib import contextmanager
from datetime import date, datetime, time as dt_time
from decimal import Decimal
from typing import Any, Iterator

import psycopg2
from psycopg2.extras import RealDictCursor

from app.config import get_db_settings


class DatabaseExecutionError(Exception):
    """
    Encapsula qualquer erro retornado pelo PostgreSQL (constraints, triggers,
    functions RAISE EXCEPTION ou falha de conexão) para repasse fiel ao cliente.
    """

    def __init__(
        self,
        message: str,
        sqlstate: str | None,
        status_code: int,
        meta_sql: dict[str, Any],
    ) -> None:
        super().__init__(message)
        self.message = message
        self.sqlstate = sqlstate
        self.status_code = status_code
        self.meta_sql = meta_sql


def formatar_sql(sql: str) -> str:
    """Remove indentação excedente de strings SQL multilinhas para exibição limpa."""
    return textwrap.dedent(sql).strip()


def normalizar_valor(valor: Any) -> Any:
    """Converte tipos nativos do psycopg2 (Decimal, date, datetime) para JSON limpo."""
    if isinstance(valor, Decimal):
        return float(valor)
    if isinstance(valor, (datetime, date, dt_time)):
        return valor.isoformat()
    if isinstance(valor, dict):
        return {k: normalizar_valor(v) for k, v in valor.items()}
    if isinstance(valor, list):
        return [normalizar_valor(item) for item in valor]
    return valor


def extrair_erro_postgres(
    exc: psycopg2.Error, cfg: dict[str, str | int] | None = None
) -> tuple[str, str | None, int]:
    """
    Extrai a mensagem primária limpa do PostgreSQL (ex.: texto do RAISE EXCEPTION)
    e define o código HTTP correspondente sem mascarar a regra do banco.
    """
    sqlstate = getattr(exc, "pgcode", None)
    diag = getattr(exc, "diag", None)
    msg_primaria = getattr(diag, "message_primary", None) if diag else None

    if msg_primaria:
        mensagem = msg_primaria.strip()
    else:
        bruto = str(exc).strip()
        if bruto:
            primeira_linha = bruto.splitlines()[0]
            for prefixo in ("ERRO:", "ERROR:", "FATAL:"):
                if primeira_linha.upper().startswith(prefixo):
                    primeira_linha = primeira_linha[len(prefixo) :].strip()
                    break
            mensagem = primeira_linha
        elif isinstance(exc, psycopg2.OperationalError) and cfg:
            mensagem = (
                f"Não foi possível conectar ao PostgreSQL em "
                f"{cfg['host']}:{cfg['port']}/{cfg['dbname']} com a role '{cfg['user']}'. "
                "Verifique se o PostgreSQL está ativo, se APP_PGDATABASE no .env corresponde "
                "ao nome do seu banco e se sql/roles.sql já foi executado."
            )
        else:
            mensagem = "Erro reportado pelo PostgreSQL."

    if isinstance(exc, psycopg2.OperationalError):
        status_code = 503
        sqlstate = sqlstate or "08006"
    elif sqlstate == "23P01":  # exclusion_violation (conflito de horário GiST)
        status_code = 409
    elif sqlstate == "42501":  # insufficient_privilege (segurança da role)
        status_code = 403
    else:
        status_code = 400

    return mensagem, sqlstate, status_code


@contextmanager
def abrir_conexao() -> Iterator[tuple[psycopg2.extensions.connection, dict[str, str | int]]]:
    """
    Abre uma conexão direta via psycopg2 (sem ORM), autenticada com a role
    configurada (padrão: `app_reservas`), fazendo commit ou rollback automático.
    """
    cfg = get_db_settings()
    conn = psycopg2.connect(
        host=str(cfg["host"]),
        port=int(cfg["port"]),
        dbname=str(cfg["dbname"]),
        user=str(cfg["user"]),
        password=str(cfg["password"]),
        connect_timeout=5,
    )
    conn.set_client_encoding("UTF8")
    try:
        yield conn, cfg
        conn.commit()
    except Exception:
        if not conn.closed:
            conn.rollback()
        raise
    finally:
        if not conn.closed:
            conn.close()


def executar_sql(
    sql: str,
    params: tuple[Any, ...] | list[Any] = (),
    *,
    operacao: str,
    objeto_banco: str,
    apenas_um: bool = False,
) -> tuple[Any, dict[str, Any]]:
    """
    Executa um comando SQL parametrizado puro no PostgreSQL e retorna
    `(dados_normalizados, meta_sql)` para alimentar a UI e o Console SQL.
    """
    cfg = get_db_settings()
    sql_limpo = formatar_sql(sql)
    lista_params = [normalizar_valor(p) for p in params]
    inicio = time.perf_counter()

    try:
        with abrir_conexao() as (conn, _):
            with conn.cursor(cursor_factory=RealDictCursor) as cur:
                cur.execute(sql_limpo, tuple(params))
                if cur.description is None:
                    resultado: Any = None
                elif apenas_um:
                    linha = cur.fetchone()
                    resultado = dict(linha) if linha is not None else None
                else:
                    resultado = [dict(linha) for linha in cur.fetchall()]

        duracao_ms = round((time.perf_counter() - inicio) * 1000, 2)
        meta_sql = {
            "operacao": operacao,
            "objeto_banco": objeto_banco,
            "role": str(cfg["user"]),
            "comando_sql": sql_limpo,
            "parametros": lista_params,
            "duracao_ms": duracao_ms,
            "sucesso": True,
            "sqlstate": "00000",
        }
        return normalizar_valor(resultado), meta_sql

    except psycopg2.Error as exc:
        duracao_ms = round((time.perf_counter() - inicio) * 1000, 2)
        mensagem, sqlstate, status_code = extrair_erro_postgres(exc, cfg)
        meta_sql = {
            "operacao": operacao,
            "objeto_banco": objeto_banco,
            "role": str(cfg["user"]),
            "comando_sql": sql_limpo,
            "parametros": lista_params,
            "duracao_ms": duracao_ms,
            "sucesso": False,
            "sqlstate": sqlstate,
            "erro": mensagem,
        }
        raise DatabaseExecutionError(
            message=mensagem,
            sqlstate=sqlstate,
            status_code=status_code,
            meta_sql=meta_sql,
        ) from exc
