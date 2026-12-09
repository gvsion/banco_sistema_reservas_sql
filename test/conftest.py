from __future__ import annotations

import os
import subprocess
import sys
import time
from pathlib import Path
from typing import Callable, Iterator

import psycopg2
import pytest


ROOT_DIR = Path(__file__).resolve().parent.parent
if str(ROOT_DIR) not in sys.path:
    sys.path.insert(0, str(ROOT_DIR))
SQL_DIR = ROOT_DIR / "sql"
TEST_DIR = Path(__file__).resolve().parent
TEST_SQL_DIR = TEST_DIR / "sql"
COMPOSE_FILE = TEST_DIR / "docker-compose.test.yml"

# Ordem oficial documentada no README.md
BOOTSTRAP_SCRIPTS = [
    "schema.sql",
    "trigger_regras.sql",
    "trigger_auditoria.sql",
    "functions.sql",
    "views_reserva.sql",
    "seed_inicial.sql",
    "seed_reservas.sql",
    "indices.sql",
    "roles.sql",
]


def _run_compose(*args: str, check: bool = True) -> subprocess.CompletedProcess[str]:
    cmd = ["docker", "compose", "-f", str(COMPOSE_FILE), *args]
    result = subprocess.run(cmd, capture_output=True, text=True)
    if check and result.returncode != 0:
        raise RuntimeError(
            f"Falha ao executar {' '.join(cmd)} (exit={result.returncode}).\n"
            f"STDOUT:\n{result.stdout}\n"
            f"STDERR:\n{result.stderr}\n"
            "Verifique se o Docker Desktop está em execução."
        )
    return result


def _open_connection(
    host: str,
    port: int,
    dbname: str,
    user: str,
    password: str,
    autocommit: bool = False,
):
    conn = psycopg2.connect(
        host=host,
        port=port,
        dbname=dbname,
        user=user,
        password=password,
        connect_timeout=5,
    )
    conn.set_client_encoding("UTF8")
    conn.autocommit = autocommit
    return conn


def _wait_for_postgres(
    host: str,
    port: int,
    dbname: str,
    user: str,
    password: str,
    timeout_s: float = 45.0,
) -> None:
    deadline = time.monotonic() + timeout_s
    last_error: Exception | None = None
    while time.monotonic() < deadline:
        try:
            conn = _open_connection(host, port, dbname, user, password, autocommit=True)
            with conn.cursor() as cur:
                cur.execute("SELECT 1;")
            conn.close()
            return
        except psycopg2.OperationalError as exc:
            last_error = exc
            time.sleep(0.5)
    raise RuntimeError(
        f"PostgreSQL de teste não ficou disponível em {host}:{port}/{dbname} "
        f"após {timeout_s:.0f}s. Último erro: {last_error}"
    )


def _execute_sql_file(conn, path: Path) -> None:
    sql_text = path.read_text(encoding="utf-8")
    with conn.cursor() as cur:
        cur.execute(sql_text)


@pytest.fixture(scope="session")
def db_config() -> Iterator[dict]:
    """
    Sobe um container PostgreSQL 18 isolado (porta 5433, tmpfs),
    executa todos os scripts de sql/ na ordem oficial e limpa ao final.

    Variáveis de ambiente opcionais:
      - TEST_PG_EXTERNAL=1 : usa um PostgreSQL externo já configurado (sem Docker).
      - KEEP_TEST_DB=1     : mantém o container ativo ao terminar a suíte.
    """
    external = os.getenv("TEST_PG_EXTERNAL", "0") == "1"
    keep_db = os.getenv("KEEP_TEST_DB", "0") == "1"

    cfg = {
        "host": os.getenv("TEST_PGHOST", os.getenv("PGHOST", "127.0.0.1")),
        "port": int(os.getenv("TEST_PGPORT", os.getenv("PGPORT", "5433"))),
        "dbname": os.getenv("TEST_PGDATABASE", os.getenv("PGDATABASE", "sistema_reservas_test")),
        "admin_user": os.getenv("TEST_PGUSER", os.getenv("PGUSER", "postgres")),
        "admin_password": os.getenv("TEST_PGPASSWORD", os.getenv("PGPASSWORD", "postgres_test")),
        "app_user": "app_reservas",
        "app_password": "app_reservas_123",
    }

    if not external:
        _run_compose("down", "-v", check=False)
        _run_compose("up", "-d", "--wait", check=True)

    try:
        _wait_for_postgres(
            cfg["host"],
            cfg["port"],
            cfg["dbname"],
            cfg["admin_user"],
            cfg["admin_password"],
        )

        if not external:
            boot_conn = _open_connection(
                cfg["host"],
                cfg["port"],
                cfg["dbname"],
                cfg["admin_user"],
                cfg["admin_password"],
                autocommit=True,
            )
            try:
                for script_name in BOOTSTRAP_SCRIPTS:
                    script_path = SQL_DIR / script_name
                    assert script_path.exists(), f"Script obrigatório não encontrado: {script_path}"
                    _execute_sql_file(boot_conn, script_path)
            finally:
                boot_conn.close()

        yield cfg
    finally:
        if not external and not keep_db:
            _run_compose("down", "-v", check=False)


@pytest.fixture(scope="session")
def connect_admin(db_config: dict) -> Callable[..., psycopg2.extensions.connection]:
    def _factory(autocommit: bool = False):
        return _open_connection(
            db_config["host"],
            db_config["port"],
            db_config["dbname"],
            db_config["admin_user"],
            db_config["admin_password"],
            autocommit=autocommit,
        )

    return _factory


@pytest.fixture(scope="session")
def connect_app(db_config: dict) -> Callable[..., psycopg2.extensions.connection]:
    def _factory(autocommit: bool = False):
        return _open_connection(
            db_config["host"],
            db_config["port"],
            db_config["dbname"],
            db_config["app_user"],
            db_config["app_password"],
            autocommit=autocommit,
        )

    return _factory


@pytest.fixture
def admin_conn(connect_admin):
    conn = connect_admin(autocommit=False)
    try:
        yield conn
    finally:
        if not conn.closed:
            conn.rollback()
            conn.close()


@pytest.fixture
def app_conn(connect_app):
    conn = connect_app(autocommit=False)
    try:
        yield conn
    finally:
        if not conn.closed:
            conn.rollback()
            conn.close()
