from __future__ import annotations

from collections import defaultdict
from decimal import Decimal

from conftest import SQL_DIR


def _load_analytical_queries() -> list[str]:
    """
    Lê sql/consultas_analiticas.sql e extrai exatamente as 5 consultas SQL.
    """
    raw = (SQL_DIR / "consultas_analiticas.sql").read_text(encoding="utf-8")
    queries: list[str] = []
    for chunk in raw.split(";"):
        lines = [
            line
            for line in chunk.splitlines()
            if line.strip() and not line.strip().startswith("--")
        ]
        if lines:
            queries.append("\n".join(lines))
    assert len(queries) == 5, f"Esperadas 5 consultas em consultas_analiticas.sql, encontradas {len(queries)}."
    return queries


def test_cinco_consultas_analiticas_reais(admin_conn) -> None:
    """
    Seção 3.4:
    Executa as 5 consultas reais de sql/consultas_analiticas.sql sobre a massa
    de >= 10.000 reservas e valida colunas, resultados e invariantes de negócio.
    """
    queries = _load_analytical_queries()

    with admin_conn.cursor() as cur:
        # ----------------------------------------------------
        # Consulta 1 — JOIN múltiplo (5 tabelas)
        # ----------------------------------------------------
        cur.execute(queries[0])
        cols_1 = [d.name for d in cur.description]
        rows_1 = cur.fetchall()
        assert cols_1 == [
            "id_reserva",
            "codigo_laboratorio",
            "capacidade",
            "qtd_computadores",
            "data_reserva",
            "hora_inicio",
            "hora_fim",
            "responsavel",
            "perfil_usuario",
        ]
        assert len(rows_1) > 0, "Consulta 1 deveria retornar reservas futuras em laboratórios com computadores."
        for row in rows_1:
            assert row[1].startswith("LAB-"), f"Esperado laboratório, obtido {row[1]}"
            assert row[3] > 0, "Laboratório deveria possuir > 0 computadores."

        # ----------------------------------------------------
        # Consulta 2 — GROUP BY + HAVING (>= 300 reservas e > 15% cancelamento)
        # ----------------------------------------------------
        cur.execute(queries[1])
        cols_2 = [d.name for d in cur.description]
        rows_2 = cur.fetchall()
        assert cols_2 == [
            "id_usuario",
            "nome",
            "matricula",
            "tipo",
            "total_reservas",
            "total_ativas",
            "total_canceladas",
            "taxa_cancelamento_pct",
        ]
        assert len(rows_2) > 0, "Consulta 2 deveria retornar usuários com >= 300 reservas e > 15% de cancelamento."
        for row in rows_2:
            total, ativas, canceladas, taxa = row[4], row[5], row[6], row[7]
            assert total >= 300
            assert ativas + canceladas == total
            assert taxa > Decimal("15.00")

        # ----------------------------------------------------
        # Consulta 3 — Subconsulta (salas acima da média geral nos últimos 12 meses)
        # ----------------------------------------------------
        cur.execute(queries[2])
        cols_3 = [d.name for d in cur.description]
        rows_3 = cur.fetchall()
        assert cols_3 == [
            "codigo_sala",
            "tipo_sala",
            "capacidade",
            "total_reservas_ativas",
            "total_horas_reservadas",
        ]
        assert len(rows_3) > 0, "Consulta 3 deveria retornar salas acima da média institucional."

        # Recalcula a média institucional de forma independente para validar o HAVING
        cur.execute(
            """
            SELECT AVG(horas) FROM (
                SELECT s.id_sala,
                       COALESCE(SUM(EXTRACT(EPOCH FROM (r.data_fim - r.data_inicio)) / 3600.0), 0) AS horas
                FROM sala s
                LEFT JOIN reserva r
                    ON r.id_sala = s.id_sala
                   AND r.status = 'ATIVA'
                   AND r.data_inicio >= NOW() - INTERVAL '12 months'
                   AND r.data_inicio < NOW()
                GROUP BY s.id_sala
            ) t;
            """
        )
        media_institucional = cur.fetchone()[0]
        for row in rows_3:
            assert row[4] > media_institucional

        # ----------------------------------------------------
        # Consulta 4 — CTE encadeada (demanda por faixa horária x tipo_sala)
        # ----------------------------------------------------
        cur.execute(queries[3])
        cols_4 = [d.name for d in cur.description]
        rows_4 = cur.fetchall()
        assert cols_4 == [
            "tipo_sala",
            "faixa_inicio",
            "total_reservas",
            "total_ativas",
            "total_canceladas",
            "taxa_cancelamento_pct",
            "participacao_categoria_pct",
        ]
        # 2 categorias (SALA, LABORATORIO) x 7 faixas (08:00..20:00) = 14 linhas
        assert len(rows_4) == 14
        soma_participacao: dict[str, Decimal] = defaultdict(Decimal)
        for row in rows_4:
            soma_participacao[row[0]] += row[6]
        for categoria in ("SALA", "LABORATORIO"):
            assert Decimal("99.90") <= soma_participacao[categoria] <= Decimal("100.10"), (
                f"Soma de participação da categoria {categoria} deveria ficar próxima de 100%, obtido {soma_participacao[categoria]}"
            )

        # ----------------------------------------------------
        # Consulta 5 — Window Functions (RANK, FIRST_VALUE, LAG sobre mv_ocupacao_mensal)
        # ----------------------------------------------------
        cur.execute(queries[4])
        cols_5 = [d.name for d in cur.description]
        rows_5 = cur.fetchall()
        assert cols_5 == [
            "mes",
            "tipo_sala",
            "posicao_categoria",
            "codigo_sala",
            "total_reservas",
            "horas_ocupadas",
            "taxa_ocupacao_pct",
            "dif_para_lider_pp",
            "variacao_mes_anterior_pp",
        ]
        # 3 meses fechados x 12 salas = 36 linhas
        assert len(rows_5) == 36

        # Líder de cada (mes, tipo_sala) tem posicao = 1 e dif_para_lider_pp = 0.00
        lideres = [r for r in rows_5 if r[2] == 1]
        assert len(lideres) >= 6  # ao menos 1 líder por (mes, tipo_sala) em 3 meses x 2 categorias
        for lider in lideres:
            assert lider[7] == Decimal("0.00")

        # Confirma SALA-301 presente com 0.00% no mês fechado mais recente
        mes_mais_recente = max(r[0] for r in rows_5)
        s301_recente = [r for r in rows_5 if r[0] == mes_mais_recente and r[3] == "SALA-301"]
        assert len(s301_recente) == 1
        assert s301_recente[0][6] == Decimal("0.00")
