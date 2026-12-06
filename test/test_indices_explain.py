from __future__ import annotations

from typing import Any

from conftest import SQL_DIR


BENCHMARK_1_SQL = """
EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON)
SELECT id_reserva, codigo_sala, data_reserva, hora_inicio, hora_fim, status
FROM v_reservas_usuario
WHERE id_usuario = (SELECT id_usuario FROM usuario WHERE matricula = 'ALU2026001')
ORDER BY data_inicio DESC
LIMIT 20;
"""

BENCHMARK_2_SQL = """
EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON)
SELECT id_reserva, codigo_sala, data_reserva, hora_inicio, hora_fim, nome_usuario
FROM v_agenda_dia
WHERE data_inicio >= ((CURRENT_DATE - 30)::TIMESTAMP AT TIME ZONE 'America/Sao_Paulo')
  AND data_inicio <  ((CURRENT_DATE - 29)::TIMESTAMP AT TIME ZONE 'America/Sao_Paulo');
"""


def _walk_plan_nodes(node: dict[str, Any]) -> list[dict[str, Any]]:
    nodes = [node]
    for child in node.get("Plans", []):
        nodes.extend(_walk_plan_nodes(child))
    return nodes


def test_refresh_materialized_view_concurrently(connect_admin) -> None:
    """
    Seção 3.4:
    Valida que o índice único `idx_mv_ocupacao_mensal_sala_mes` permite
    executar REFRESH MATERIALIZED VIEW CONCURRENTLY sem bloquear leituras.
    """
    conn = connect_admin(autocommit=True)
    try:
        with conn.cursor() as cur:
            cur.execute("REFRESH MATERIALIZED VIEW CONCURRENTLY mv_ocupacao_mensal;")
            cur.execute("SELECT COUNT(*) FROM mv_ocupacao_mensal;")
            assert cur.fetchone()[0] > 0
    finally:
        conn.close()


def test_indices_explain_analyze_antes_e_depois(connect_admin) -> None:
    """
    Seção 3.4 (2 índices e comparativo EXPLAIN ANALYZE antes e depois):
    Remove temporariamente os 2 índices de sql/indices.sql, comprova Seq Scan
    na tabela reserva nos 2 benchmarks de docs/explain_analyze.md, reaplica
    sql/indices.sql e comprova uso dos índices B-tree (eliminando Seq Scan e
    o nó de Sort no Benchmark 1).
    """
    indices_sql = (SQL_DIR / "indices.sql").read_text(encoding="utf-8")
    conn = connect_admin(autocommit=True)
    try:
        with conn.cursor() as cur:
            # --- ANTES DOS ÍNDICES ---
            cur.execute("DROP INDEX IF EXISTS idx_reserva_usuario_inicio;")
            cur.execute("DROP INDEX IF EXISTS idx_reserva_inicio_ativa;")
            cur.execute("ANALYZE reserva;")

            cur.execute(BENCHMARK_1_SQL)
            plan_b1_before = cur.fetchone()[0][0]["Plan"]
            nodes_b1_before = _walk_plan_nodes(plan_b1_before)
            assert any(
                n.get("Node Type") == "Seq Scan" and n.get("Relation Name") == "reserva"
                for n in nodes_b1_before
            ), "Sem índices, Benchmark 1 deveria fazer Seq Scan em reserva."

            cur.execute(BENCHMARK_2_SQL)
            plan_b2_before = cur.fetchone()[0][0]["Plan"]
            nodes_b2_before = _walk_plan_nodes(plan_b2_before)
            assert any(
                n.get("Node Type") == "Seq Scan" and n.get("Relation Name") == "reserva"
                for n in nodes_b2_before
            ), "Sem índices, Benchmark 2 deveria fazer Seq Scan em reserva."

            # --- DEPOIS DOS ÍNDICES (reaplica sql/indices.sql) ---
            cur.execute(indices_sql)

            cur.execute(BENCHMARK_1_SQL)
            plan_b1_after = cur.fetchone()[0][0]["Plan"]
            nodes_b1_after = _walk_plan_nodes(plan_b1_after)
            idx_nodes_b1 = [
                n for n in nodes_b1_after
                if n.get("Index Name") == "idx_reserva_usuario_inicio"
            ]
            assert idx_nodes_b1, "Após indices.sql, Benchmark 1 deveria usar idx_reserva_usuario_inicio."
            assert not any(
                n.get("Node Type") == "Seq Scan" and n.get("Relation Name") == "reserva"
                for n in nodes_b1_after
            ), "Benchmark 1 não deveria mais fazer Seq Scan em reserva."
            assert idx_nodes_b1[0].get("Actual Rows", 0) < 1500, (
                "Benchmark 1 com índice deveria ler apenas as reservas do usuário (não toda a tabela)."
            )

            cur.execute(BENCHMARK_2_SQL)
            plan_b2_after = cur.fetchone()[0][0]["Plan"]
            nodes_b2_after = _walk_plan_nodes(plan_b2_after)
            idx_nodes_b2 = [
                n for n in nodes_b2_after
                if n.get("Index Name") == "idx_reserva_inicio_ativa"
            ]
            assert idx_nodes_b2, "Após indices.sql, Benchmark 2 deveria usar idx_reserva_inicio_ativa."
            assert not any(
                n.get("Node Type") == "Seq Scan" and n.get("Relation Name") == "reserva"
                for n in nodes_b2_after
            ), "Benchmark 2 não deveria mais fazer Seq Scan em reserva."
            assert idx_nodes_b2[0].get("Actual Rows", 0) < 200, (
                "Benchmark 2 com índice parcial deveria ler apenas as reservas ativas do dia consultado."
            )
    finally:
        # Garante que os índices sempre permaneçam criados mesmo em caso de falha
        with conn.cursor() as cur:
            cur.execute(indices_sql)
        conn.close()
