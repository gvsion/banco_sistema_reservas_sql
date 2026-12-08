from __future__ import annotations

from pydantic import BaseModel


class CriarReservaRequest(BaseModel):
    """
    Payload mínimo de transporte JSON para chamada de `criar_reserva(...)`.
    Intencionalmente NÃO valida capacidade, conflito, expediente, datas no passado
    ou limite de reservas: toda regra de negócio reside no PostgreSQL.
    """

    id_usuario: int | None = None
    id_sala: int | None = None
    data_inicio: str | None = None
    data_fim: str | None = None
    qtd_pessoas: int | None = 1


class CancelarReservaRequest(BaseModel):
    """
    Payload mínimo para chamada de `cancelar_reserva(p_id_reserva, p_id_usuario)`.
    """

    id_usuario: int | None = None
