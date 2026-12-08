CREATE TYPE op_code AS ENUM ('adicionada', 'removida');
CREATE EXTENSION IF NOT EXISTS btree_gist;

CREATE TABLE usuarios (
    id_usuario INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    nome_usario VARCHAR(255) NOT NULL
);

CREATE TABLE salas (
    id_sala INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    nome_sala VARCHAR(255) NOT NULL UNIQUE
);

CREATE TABLE recursos (
    id_recurso INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    nome_recurso VARCHAR(255) NOT NULL UNIQUE
);

CREATE TABLE sala_recurso (
    id_sala INT NOT NULL,
    id_recurso INT NOT NULL,
    unidades INT NOT NULL,
    CONSTRAINT recurso_negativo CHECK (unidades > 0),
    PRIMARY KEY (id_sala, id_recurso),
    FOREIGN KEY (id_sala) REFERENCES salas(id_sala) ON DELETE CASCADE ON UPDATE CASCADE,
    FOREIGN KEY (id_recurso) REFERENCES recursos(id_recurso) ON DELETE CASCADE ON UPDATE CASCADE
);

CREATE TABLE reservas (
    id_reserva INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    id_sala INT NOT NULL,
    id_usuario INT NOT NULL,
    periodo TSTZRANGE NOT NULL,

    CONSTRAINT sem_conflito EXCLUDE USING gist (id_sala WITH =, periodo WITH &&),
    CONSTRAINT periodo_vazio CHECK (NOT isempty(periodo)),
    CONSTRAINT periodo_negativo CHECK (upper(periodo) > lower(periodo)),
    CONSTRAINT periodo_lower CHECK (lower(periodo) IS NOT NULL),
    CONSTRAINT periodo_upper CHECK (upper(periodo) IS NOT NULL),

    FOREIGN KEY (id_sala) REFERENCES salas(id_sala) ON DELETE CASCADE ON UPDATE CASCADE,
    FOREIGN KEY (id_usuario) REFERENCES usuarios(id_usuario) ON DELETE CASCADE ON UPDATE CASCADE
);

CREATE TABLE log_reservas (
    id_reserva INT NOT NULL,
    operation op_code NOT NULL,
    op_time TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE OR REPLACE FUNCTION fn_log_reservas()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        INSERT INTO log_reservas (id_reserva, operation)
        VALUES (NEW.id_reserva, 'adicionada'::op_code);
        RETURN NEW;

    ELSIF TG_OP = 'DELETE' THEN
        INSERT INTO log_reservas (id_reserva, operation)
        VALUES (OLD.id_reserva, 'removida'::op_code);
        RETURN OLD;
    END IF;

    RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION fn_max_reservas()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF (SELECT count(*) FROM reservas WHERE id_usuario = NEW.id_usuario) >= 3 THEN
        RAISE EXCEPTION 'Usuário % atingiu o limite de 3 reservas', NEW.id_usuario;
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER max_reservas
BEFORE INSERT ON reservas
FOR EACH ROW
EXECUTE FUNCTION fn_max_reservas();

CREATE TRIGGER trg_reservas_log_insert
AFTER INSERT ON reservas
FOR EACH ROW
EXECUTE FUNCTION fn_log_reservas();

CREATE TRIGGER trg_reservas_log_delete
AFTER DELETE ON reservas
FOR EACH ROW
EXECUTE FUNCTION fn_log_reservas();

-- 3. Função de validação e criação de reserva (usando IDENTITY + RETURNING)
CREATE OR REPLACE FUNCTION fn_criar_reserva(
    p_id_sala    INT,
    p_id_usuario INT,
    p_periodo    TSTZRANGE
)
RETURNS INT
LANGUAGE plpgsql
AS $$
DECLARE
    v_novo_id INT;
    v_qtd_res INT;
BEGIN
    -- Valida o intervalo tstzrange
    IF p_periodo IS NULL
       OR isempty(p_periodo)
       OR lower(p_periodo) IS NULL
       OR upper(p_periodo) IS NULL
       OR upper(p_periodo) <= lower(p_periodo) THEN
        RAISE EXCEPTION 'Período inválido para reserva: %', p_periodo;
    END IF;

    -- Verifica se usuário e sala existem
    IF NOT EXISTS (SELECT 1 FROM usuarios WHERE id_usuario = p_id_usuario) THEN
        RAISE EXCEPTION 'Usuário % não encontrado', p_id_usuario;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM salas WHERE id_sala = p_id_sala) THEN
        RAISE EXCEPTION 'Sala % não encontrada', p_id_sala;
    END IF;

    -- Verifica limite de 3 reservas por usuário
    SELECT count(*)
    INTO v_qtd_res
    FROM reservas
    WHERE id_usuario = p_id_usuario;

    IF v_qtd_res >= 3 THEN
        RAISE EXCEPTION 'Usuário % já atingiu o limite máximo de 3 reservas', p_id_usuario;
    END IF;

    -- Insere deixando o PostgreSQL gerar id_reserva automaticamente
    INSERT INTO reservas (id_sala, id_usuario, periodo)
    VALUES (p_id_sala, p_id_usuario, p_periodo)
    RETURNING id_reserva INTO v_novo_id;

    RETURN v_novo_id;
END;
$$;

-- 4. Bloco DO para população inicial sem informar IDs manualmente
DO $$
DECLARE
    v_total_reservas INT := 10000;
    v_n_usuarios     INT := 10000 / 3 + 1; -- 3334 usuários
    v_n_salas        INT := 200;
    v_n_recursos     INT := 50;
    v_sala_id        INT;
    v_usuario_id     INT;
    v_inicio         TIMESTAMPTZ;
    v_fim            TIMESTAMPTZ;
    v_periodo        TSTZRANGE;
    v_inseridas      INT := 0;
    v_tentativas     INT := 0;
    v_max_tentativas INT := 200000;
BEGIN
    INSERT INTO usuarios (nome_usario)
    SELECT
        'Usuario ' || g || ' - ' || substr(md5(random()::text || g::text), 1, 12)
    FROM generate_series(1, v_n_usuarios) AS g;

    INSERT INTO salas (nome_sala)
    SELECT
        'Sala ' || g || ' (' || substr(md5(random()::text || g::text), 1, 8) || ')'
    FROM generate_series(1, v_n_salas) AS g;

    INSERT INTO recursos (nome_recurso)
    SELECT
        'Recurso ' || g || ' (' || substr(md5(random()::text || g::text), 1, 8) || ')'
    FROM generate_series(1, v_n_recursos) AS g;

    INSERT INTO sala_recurso (id_sala, id_recurso, unidades)
    SELECT DISTINCT
        (1 + floor(random() * v_n_salas))::int,
        (1 + floor(random() * v_n_recursos))::int,
        (1 + floor(random() * 10))::int
    FROM generate_series(1, 800)
    ON CONFLICT (id_sala, id_recurso) DO NOTHING;

    WHILE v_inseridas < v_total_reservas AND v_tentativas < v_max_tentativas LOOP
        v_tentativas := v_tentativas + 1;

        v_sala_id    := (1 + floor(random() * v_n_salas))::int;
        v_usuario_id := (1 + floor(random() * v_n_usuarios))::int;

        v_inicio := now()
                    + (floor(random() * 365 * 24 * 4) * interval '15 minutes');
        v_fim    := v_inicio
                    + ((1 + floor(random() * 4)) * interval '1 hour');
        v_periodo := tstzrange(v_inicio, v_fim, '[)');

        BEGIN
            INSERT INTO reservas (id_sala, id_usuario, periodo)
            VALUES (v_sala_id, v_usuario_id, v_periodo);

            v_inseridas := v_inseridas + 1;
        EXCEPTION
            WHEN exclusion_violation THEN
                NULL;
            WHEN raise_exception THEN
                NULL;
        END;
    END LOOP;

    IF v_inseridas < v_total_reservas THEN
        RAISE EXCEPTION 'Só foi possível inserir % de % reservas após % tentativas.',
            v_inseridas, v_total_reservas, v_max_tentativas;
    END IF;

    RAISE NOTICE 'Concluído: % reservas inseridas (log_reservas preenchido via trigger).', v_inseridas;
END $$;
