from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from conftest import (  # noqa: E402
    BOOTSTRAP_SCRIPTS,
    SQL_DIR,
    _execute_sql_file,
    _open_connection,
    _run_compose,
    _wait_for_postgres,
)


def main() -> None:
    print("1/3 Subindo container PostgreSQL 18 de demonstração na porta 5433...")
    _run_compose("down", "-v", check=False)
    _run_compose("up", "-d", "--wait", check=True)
    _wait_for_postgres("127.0.0.1", 5433, "sistema_reservas_test", "postgres", "postgres_test")

    print("2/3 Executando todos os scripts de sql/ na ordem oficial (incluindo >= 10k reservas e role app_reservas)...")
    conn = _open_connection(
        "127.0.0.1",
        5433,
        "sistema_reservas_test",
        "postgres",
        "postgres_test",
        autocommit=True,
    )
    try:
        for script_name in BOOTSTRAP_SCRIPTS:
            print(f"    -> Aplicando sql/{script_name}")
            _execute_sql_file(conn, SQL_DIR / script_name)
    finally:
        conn.close()

    print("\n3/3 Banco de demonstração pronto em 127.0.0.1:5433/sistema_reservas_test!")
    print("Para iniciar a aplicação web conectada a este banco, execute no PowerShell:")
    print('  $env:APP_PGPORT="5433"; $env:APP_PGDATABASE="sistema_reservas_test"; python -m uvicorn app.main:app --reload')


if __name__ == "__main__":
    main()
