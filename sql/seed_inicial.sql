-- ============================================================
-- seed_inicial.sql
-- Catálogo inicial: salas, recursos, sala_recurso e usuários
-- Pré-requisito: sql/schema.sql
-- ============================================================

BEGIN;

-- ------------------------------------------------------------
-- 1. Salas e Laboratórios (12 espaços)
-- ------------------------------------------------------------
INSERT INTO sala (codigo, capacidade, tipo) VALUES
    ('SALA-101', 40, 'SALA'),
    ('SALA-102', 35, 'SALA'),
    ('SALA-103', 30, 'SALA'),
    ('SALA-201', 50, 'SALA'),
    ('SALA-202', 45, 'SALA'),
    ('SALA-203', 25, 'SALA'),
    ('SALA-301', 60, 'SALA'),
    ('LAB-01',   30, 'LABORATORIO'),
    ('LAB-02',   30, 'LABORATORIO'),
    ('LAB-03',   25, 'LABORATORIO'),
    ('LAB-04',   20, 'LABORATORIO'),
    ('LAB-05',   20, 'LABORATORIO')
ON CONFLICT (codigo) DO NOTHING;

-- ------------------------------------------------------------
-- 2. Recursos (8 itens de catálogo)
-- ------------------------------------------------------------
INSERT INTO recurso (nome, descricao) VALUES
    ('Projetor Full HD',       'Projetor multimídia com entrada HDMI e tela retrátil'),
    ('Ar-condicionado',        'Sistema de climatização split de alta capacidade'),
    ('Quadro Branco',          'Quadro branco magnético para pincel atômico'),
    ('Computador Desktop',     'Estação de trabalho com Linux/PostgreSQL e IDEs instaladas'),
    ('Sistema de Som',         'Caixas acústicas amplificadas com microfone sem fio'),
    ('Lousa Interativa',       'Display interativo sensível ao toque para apresentações'),
    ('Bancada de Eletrônica',  'Bancada com fonte DC, osciloscópio e multímetro digital'),
    ('Switch Gerenciável',     'Switch camada 2/3 para práticas de redes de computadores')
ON CONFLICT (nome) DO NOTHING;

-- ------------------------------------------------------------
-- 3. Alocação N:N de recursos por sala (sala_recurso)
-- ------------------------------------------------------------
INSERT INTO sala_recurso (id_sala, id_recurso, quantidade)
SELECT s.id_sala, r.id_recurso, v.quantidade
FROM (VALUES
    -- Salas de aula
    ('SALA-101', 'Projetor Full HD',      1),
    ('SALA-101', 'Ar-condicionado',       2),
    ('SALA-101', 'Quadro Branco',         1),

    ('SALA-102', 'Projetor Full HD',      1),
    ('SALA-102', 'Ar-condicionado',       1),
    ('SALA-102', 'Quadro Branco',         1),

    ('SALA-103', 'Ar-condicionado',       1),
    ('SALA-103', 'Quadro Branco',         1),

    ('SALA-201', 'Projetor Full HD',      1),
    ('SALA-201', 'Ar-condicionado',       2),
    ('SALA-201', 'Quadro Branco',         2),
    ('SALA-201', 'Sistema de Som',        1),

    ('SALA-202', 'Projetor Full HD',      1),
    ('SALA-202', 'Ar-condicionado',       2),
    ('SALA-202', 'Quadro Branco',         1),

    ('SALA-203', 'Ar-condicionado',       1),
    ('SALA-203', 'Quadro Branco',         1),
    ('SALA-203', 'Lousa Interativa',      1),

    ('SALA-301', 'Projetor Full HD',      2),
    ('SALA-301', 'Ar-condicionado',       3),
    ('SALA-301', 'Sistema de Som',        2),
    ('SALA-301', 'Lousa Interativa',      1),

    -- Laboratórios
    ('LAB-01',   'Projetor Full HD',      1),
    ('LAB-01',   'Ar-condicionado',       2),
    ('LAB-01',   'Quadro Branco',         1),
    ('LAB-01',   'Computador Desktop',   30),

    ('LAB-02',   'Projetor Full HD',      1),
    ('LAB-02',   'Ar-condicionado',       2),
    ('LAB-02',   'Quadro Branco',         1),
    ('LAB-02',   'Computador Desktop',   30),

    ('LAB-03',   'Projetor Full HD',      1),
    ('LAB-03',   'Ar-condicionado',       2),
    ('LAB-03',   'Computador Desktop',   25),
    ('LAB-03',   'Switch Gerenciável',    4),

    ('LAB-04',   'Ar-condicionado',       2),
    ('LAB-04',   'Quadro Branco',         1),
    ('LAB-04',   'Bancada de Eletrônica',10),
    ('LAB-04',   'Computador Desktop',   10),

    ('LAB-05',   'Projetor Full HD',      1),
    ('LAB-05',   'Ar-condicionado',       2),
    ('LAB-05',   'Lousa Interativa',      1),
    ('LAB-05',   'Computador Desktop',   20)
) AS v(codigo_sala, nome_recurso, quantidade)
JOIN sala s    ON s.codigo = v.codigo_sala
JOIN recurso r ON r.nome   = v.nome_recurso
ON CONFLICT (id_sala, id_recurso) DO NOTHING;

-- ------------------------------------------------------------
-- 4. Usuários (22 Alunos + 8 Professores = 30 usuários)
-- ------------------------------------------------------------
INSERT INTO usuario (nome, email, matricula, tipo) VALUES
    -- Alunos
    ('Ana Beatriz Costa',       'ana.costa@instituicao.edu.br',        'ALU2026001', 'ALUNO'),
    ('Bruno Henrique Silva',    'bruno.silva@instituicao.edu.br',      'ALU2026002', 'ALUNO'),
    ('Camila Ferreira Lima',    'camila.lima@instituicao.edu.br',      'ALU2026003', 'ALUNO'),
    ('Daniel Oliveira Rocha',   'daniel.rocha@instituicao.edu.br',     'ALU2026004', 'ALUNO'),
    ('Eduarda Martins Alves',   'eduarda.alves@instituicao.edu.br',    'ALU2026005', 'ALUNO'),
    ('Felipe Souza Pereira',    'felipe.pereira@instituicao.edu.br',   'ALU2026006', 'ALUNO'),
    ('Gabriela Nunes Santos',   'gabriela.santos@instituicao.edu.br',  'ALU2026007', 'ALUNO'),
    ('Henrique Mendes Dias',    'henrique.dias@instituicao.edu.br',    'ALU2026008', 'ALUNO'),
    ('Isabela Carvalho Gomes',  'isabela.gomes@instituicao.edu.br',    'ALU2026009', 'ALUNO'),
    ('João Pedro Araújo',       'joao.araujo@instituicao.edu.br',      'ALU2026010', 'ALUNO'),
    ('Larissa Ribeiro Melo',    'larissa.melo@instituicao.edu.br',     'ALU2026011', 'ALUNO'),
    ('Lucas Teixeira Barros',   'lucas.barros@instituicao.edu.br',     'ALU2026012', 'ALUNO'),
    ('Mariana Duarte Castro',   'mariana.castro@instituicao.edu.br',   'ALU2026013', 'ALUNO'),
    ('Matheus Barbosa Freitas', 'matheus.freitas@instituicao.edu.br',  'ALU2026014', 'ALUNO'),
    ('Natália Moreira Pinto',   'natalia.pinto@instituicao.edu.br',    'ALU2026015', 'ALUNO'),
    ('Pedro Augusto Correia',   'pedro.correia@instituicao.edu.br',    'ALU2026016', 'ALUNO'),
    ('Rafael Cardoso Cunha',    'rafael.cunha@instituicao.edu.br',     'ALU2026017', 'ALUNO'),
    ('Sofia Monteiro Neves',    'sofia.neves@instituicao.edu.br',      'ALU2026018', 'ALUNO'),
    ('Thiago Vieira Machado',   'thiago.machado@instituicao.edu.br',   'ALU2026019', 'ALUNO'),
    ('Valentina Lopes Campos',  'valentina.campos@instituicao.edu.br', 'ALU2026020', 'ALUNO'),
    ('Vinícius Azevedo Nogueira','vinicius.nogueira@instituicao.edu.br','ALU2026021','ALUNO'),
    ('Yasmin Borges Farias',    'yasmin.farias@instituicao.edu.br',    'ALU2026022', 'ALUNO'),

    -- Professores
    ('Prof. Dr. André Medeiros',    'andre.medeiros@instituicao.edu.br',    'PROF2026001', 'PROFESSOR'),
    ('Profa. Dra. Carla Vasconcelos','carla.vasconcelos@instituicao.edu.br','PROF2026002', 'PROFESSOR'),
    ('Prof. Me. Diego Cavalcanti',  'diego.cavalcanti@instituicao.edu.br',  'PROF2026003', 'PROFESSOR'),
    ('Profa. Dra. Fernanda Moura',  'fernanda.moura@instituicao.edu.br',    'PROF2026004', 'PROFESSOR'),
    ('Prof. Dr. Gustavo Queiroz',   'gustavo.queiroz@instituicao.edu.br',   'PROF2026005', 'PROFESSOR'),
    ('Profa. Me. Helena Santana',   'helena.santana@instituicao.edu.br',    'PROF2026006', 'PROFESSOR'),
    ('Prof. Dr. Marcelo Tavares',   'marcelo.tavares@instituicao.edu.br',   'PROF2026007', 'PROFESSOR'),
    ('Profa. Dra. Patrícia Bezerra','patricia.bezerra@instituicao.edu.br',  'PROF2026008', 'PROFESSOR')
ON CONFLICT DO NOTHING;

COMMIT;
