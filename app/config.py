from __future__ import annotations

import os
from pathlib import Path

from dotenv import dotenv_values


ROOT_DIR = Path(__file__).resolve().parent.parent
ENV_FILE = ROOT_DIR / ".env"


def get_db_settings() -> dict[str, str | int]:
    """
    Retorna os parâmetros de conexão da aplicação usando por padrão
    a role restrita `app_reservas` (definida em sql/roles.sql).
    Prioriza variáveis explícitas do processo e lê o arquivo `.env` dinamicamente.
    """
    file_env = dotenv_values(ENV_FILE) if ENV_FILE.exists() else {}

    def _obter(chave: str, chave_legada: str | None, padrao: str) -> str:
        if os.environ.get(chave):
            return os.environ[chave]
        if file_env.get(chave):
            return str(file_env[chave])
        if chave_legada:
            if os.environ.get(chave_legada):
                return os.environ[chave_legada]
            if file_env.get(chave_legada):
                return str(file_env[chave_legada])
        return padrao

    host = _obter("APP_PGHOST", "PGHOST", "127.0.0.1")
    port_raw = _obter("APP_PGPORT", "PGPORT", "5432")
    dbname = _obter("APP_PGDATABASE", "PGDATABASE", "sistema_reservas")
    user = _obter("APP_PGUSER", None, "app_reservas")
    password = _obter("APP_PGPASSWORD", None, "app_reservas_123")

    return {
        "host": host,
        "port": int(port_raw),
        "dbname": dbname,
        "user": user,
        "password": password,
    }
