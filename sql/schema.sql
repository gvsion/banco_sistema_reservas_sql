CREATE EXTENSION IF NOT EXISTS btree_gist;

CREATE TYPE tipo_usuario AS ENUM (
    'ALUNO',
    'PROFESSOR'
);

CREATE TYPE tipo_sala AS ENUM (
    'SALA',
    'LABORATORIO'
);

CREATE TYPE status_reserva AS ENUM (
    'ATIVA',
    'CANCELADA'
);

CREATE TYPE operacao_log AS ENUM (
    'CRIACAO',
    'ALTERACAO',
    'CANCELAMENTO'
);

CREATE TABLE usuario (
    id_usuario SERIAL PRIMARY KEY,
    nome VARCHAR(100) NOT NULL,
    email VARCHAR(150) NOT NULL UNIQUE,
    matricula VARCHAR(20) NOT NULL UNIQUE,
    tipo tipo_usuario NOT NULL
);

CREATE TABLE sala (
    id_sala SERIAL PRIMARY KEY,
    codigo VARCHAR(20) NOT NULL UNIQUE,
    capacidade INTEGER NOT NULL,
    tipo tipo_sala NOT NULL,

    CONSTRAINT ck_sala_capacidade_positiva CHECK (capacidade > 0)
);

CREATE TABLE recurso (
    id_recurso SERIAL PRIMARY KEY,
    nome VARCHAR(100) NOT NULL UNIQUE,
    descricao TEXT
);

CREATE TABLE sala_recurso (
    id_sala INTEGER NOT NULL,
    id_recurso INTEGER NOT NULL,
    quantidade INTEGER NOT NULL DEFAULT 1,

    PRIMARY KEY (id_sala, id_recurso),

    CONSTRAINT fk_sala_recurso_sala
        FOREIGN KEY (id_sala) REFERENCES sala (id_sala)
        ON DELETE CASCADE,

    CONSTRAINT fk_sala_recurso_recurso
        FOREIGN KEY (id_recurso) REFERENCES recurso (id_recurso)
        ON DELETE RESTRICT,

    CONSTRAINT ck_sala_recurso_quantidade_positiva CHECK (quantidade > 0)
);

CREATE TABLE reserva (
    id_reserva SERIAL PRIMARY KEY,
    id_usuario INTEGER NOT NULL,
    id_sala INTEGER NOT NULL,
    data_inicio TIMESTAMPTZ NOT NULL,
    data_fim TIMESTAMPTZ NOT NULL,
    status status_reserva NOT NULL DEFAULT 'ATIVA',
    data_criacao TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT fk_reserva_usuario
        FOREIGN KEY (id_usuario) REFERENCES usuario (id_usuario)
        ON DELETE RESTRICT,

    CONSTRAINT fk_reserva_sala
        FOREIGN KEY (id_sala) REFERENCES sala (id_sala)
        ON DELETE RESTRICT,

    CONSTRAINT ck_reserva_periodo_valido CHECK (data_fim > data_inicio),

    CONSTRAINT sem_conflito
        EXCLUDE USING gist (
            id_sala WITH =,
            tstzrange(data_inicio, data_fim, '[)') WITH &&
        )
        WHERE (status = 'ATIVA')
);

CREATE TABLE log_reserva (
    id_log SERIAL PRIMARY KEY,
    id_reserva INTEGER NOT NULL,
    operacao operacao_log NOT NULL,
    descricao TEXT,
    data_operacao TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT fk_log_reserva_reserva
        FOREIGN KEY (id_reserva) REFERENCES reserva (id_reserva)
        ON DELETE RESTRICT
);
