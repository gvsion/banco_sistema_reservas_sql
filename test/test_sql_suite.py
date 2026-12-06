from __future__ import annotations

from pathlib import Path

import pytest

from conftest import TEST_SQL_DIR


SQL_TEST_FILES = sorted(TEST_SQL_DIR.glob("*.sql"))


@pytest.mark.parametrize(
    "sql_file",
    SQL_TEST_FILES,
    ids=[p.name for p in SQL_TEST_FILES],
)
def test_sql_script(connect_admin, sql_file: Path) -> None:
    """
    Executa cada script SQL modular em test/sql/*.sql.
    Todos os scripts usam BEGIN ... ROLLBACK internamente para manter o banco limpo.
    """
    sql_content = sql_file.read_text(encoding="utf-8")
    conn = connect_admin(autocommit=True)
    try:
        with conn.cursor() as cur:
            cur.execute(sql_content)
    finally:
        conn.close()
