-- ============================================================================
-- 1. EXTENSÕES E TIPOS ENUMERADOS (ENUM)
-- ============================================================================
CREATE EXTENSION IF NOT EXISTS btree_gist;

CREATE TYPE status_reserva AS ENUM ('ATIVA', 'CANCELADA', 'CONCLUIDA');
CREATE TYPE op_code AS ENUM ('adicionada', 'alterada', 'cancelada', 'removida');

-- ============================================================================
-- 2. DEFINIÇÕES DAS TABELAS (3FN)
-- ============================================================================
CREATE TABLE usuarios (
    id_usuario INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    nome_usuario VARCHAR(255) NOT NULL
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
    status status_reserva NOT NULL DEFAULT 'ATIVA',

    -- Impede sobreposição apenas entre reservas ATIVAS da mesma sala
    CONSTRAINT sem_conflito EXCLUDE USING gist (id_sala WITH =, periodo WITH &&) WHERE (status = 'ATIVA'),
    CONSTRAINT periodo_vazio CHECK (NOT isempty(periodo)),
    CONSTRAINT periodo_negativo CHECK (upper(periodo) > lower(periodo)),
    CONSTRAINT periodo_lower CHECK (lower(periodo) IS NOT NULL),
    CONSTRAINT periodo_upper CHECK (upper(periodo) IS NOT NULL),

    -- RESTRICT impede apagar sala ou usuário que ainda possua histórico de reservas
    FOREIGN KEY (id_sala) REFERENCES salas(id_sala) ON DELETE RESTRICT ON UPDATE CASCADE,
    FOREIGN KEY (id_usuario) REFERENCES usuarios(id_usuario) ON DELETE RESTRICT ON UPDATE CASCADE
);

CREATE TABLE log_reservas (
    id_log BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    id_reserva INT NOT NULL,
    operation op_code NOT NULL,
    detalhes TEXT,
    op_time TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);

-- ============================================================================
-- 3. FUNÇÕES DE TRIGGER (AUDITORIA E REGRA DE NEGÓCIO)
-- ============================================================================

-- (a) Auditoria completa: INSERT, UPDATE (alteração/cancelamento) e DELETE
CREATE OR REPLACE FUNCTION fn_log_reservas()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        INSERT INTO log_reservas (id_reserva, operation, detalhes)
        VALUES (NEW.id_reserva, 'adicionada'::op_code, format('Sala %s | Usuário %s | Status %s', NEW.id_sala, NEW.id_usuario, NEW.status));
        RETURN NEW;

    ELSIF TG_OP = 'UPDATE' THEN
        IF OLD.status = 'ATIVA' AND NEW.status = 'CANCELADA' THEN
            INSERT INTO log_reservas (id_reserva, operation, detalhes)
            VALUES (NEW.id_reserva, 'cancelada'::op_code, 'Reserva cancelada');
        ELSE
            INSERT INTO log_reservas (id_reserva, operation, detalhes)
            VALUES (NEW.id_reserva, 'alterada'::op_code, format('Status: %s -> %s', OLD.status, NEW.status));
        END IF;
        RETURN NEW;

    ELSIF TG_OP = 'DELETE' THEN
        INSERT INTO log_reservas (id_reserva, operation, detalhes)
        VALUES (OLD.id_reserva, 'removida'::op_code, 'Registro excluído fisicamente');
        RETURN OLD;
    END IF;

    RETURN NULL;
END;
$$;

-- (b) Regra de negócio: máximo de 3 reservas ATIVAS e FUTURAS por usuário
CREATE OR REPLACE FUNCTION fn_max_reservas()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_ativas_futuras INT;
BEGIN
    IF NEW.status = 'ATIVA' THEN
        SELECT count(*)
        INTO v_ativas_futuras
        FROM reservas
        WHERE id_usuario = NEW.id_usuario
          AND status = 'ATIVA'
          AND upper(periodo) > now()
          AND (TG_OP = 'INSERT' OR id_reserva <> NEW.id_reserva);

        IF v_ativas_futuras >= 3 THEN
            RAISE EXCEPTION 'Usuário % atingiu o limite máximo de 3 reservas ativas futuras.', NEW.id_usuario;
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_max_reservas
BEFORE INSERT OR UPDATE OF id_usuario, status, periodo ON reservas
FOR EACH ROW
EXECUTE FUNCTION fn_max_reservas();

CREATE TRIGGER trg_reservas_log
AFTER INSERT OR UPDATE OR DELETE ON reservas
FOR EACH ROW
EXECUTE FUNCTION fn_log_reservas();

-- ============================================================================
-- 4. FUNCTIONS / PROCEDURES DA APLICAÇÃO
-- ============================================================================

-- Funcionalidade 2: Criar reserva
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
BEGIN
    IF p_periodo IS NULL
       OR isempty(p_periodo)
       OR lower(p_periodo) IS NULL
       OR upper(p_periodo) IS NULL
       OR upper(p_periodo) <= lower(p_periodo) THEN
        RAISE EXCEPTION 'Período inválido para reserva: %', p_periodo;
    END IF;

    IF lower(p_periodo) < now() THEN
        RAISE EXCEPTION 'Não é permitido criar reservas no passado.';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM usuarios WHERE id_usuario = p_id_usuario) THEN
        RAISE EXCEPTION 'Usuário % não encontrado.', p_id_usuario;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM salas WHERE id_sala = p_id_sala) THEN
        RAISE EXCEPTION 'Sala % não encontrada.', p_id_sala;
    END IF;

    INSERT INTO reservas (id_sala, id_usuario, periodo, status)
    VALUES (p_id_sala, p_id_usuario, p_periodo, 'ATIVA')
    RETURNING id_reserva INTO v_novo_id;

    RETURN v_novo_id;
EXCEPTION
    WHEN exclusion_violation THEN
        RAISE EXCEPTION 'Conflito de horário: a sala % já está reservada neste intervalo.', p_id_sala;
END;
$$;

-- Funcionalidade 3: Cancelar reserva
CREATE OR REPLACE FUNCTION fn_cancelar_reserva(
    p_id_reserva INT,
    p_id_usuario INT
)
RETURNS BOOLEAN
LANGUAGE plpgsql
AS $$
DECLARE
    v_status status_reserva;
    v_dono   INT;
BEGIN
    SELECT status, id_usuario
    INTO v_status, v_dono
    FROM reservas
    WHERE id_reserva = p_id_reserva
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Reserva % não encontrada.', p_id_reserva;
    END IF;

    IF v_dono <> p_id_usuario THEN
        RAISE EXCEPTION 'Usuário % não tem permissão para cancelar a reserva %.', p_id_usuario, p_id_reserva;
    END IF;

    IF v_status <> 'ATIVA' THEN
        RAISE EXCEPTION 'Apenas reservas ATIVAS podem ser canceladas (status atual: %).', v_status;
    END IF;

    UPDATE reservas
    SET status = 'CANCELADA'
    WHERE id_reserva = p_id_reserva;

    RETURN TRUE;
END;
$$;

-- Taxa de ocupação (regra de reservas por mês)
CREATE OR REPLACE FUNCTION taxa_ocupacao(
    p_id_sala INT,
    p_mes     TIMESTAMPTZ
)
RETURNS DOUBLE PRECISION
LANGUAGE plpgsql
AS $$
DECLARE
    v_inicio_mes   TIMESTAMPTZ;
    v_fim_mes      TIMESTAMPTZ;
    v_janela_mes   TSTZRANGE;
    v_qtd_reservas INT;
    v_dias_mes     NUMERIC;
BEGIN
    IF p_mes IS NULL THEN
        RETURN NULL;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM salas WHERE id_sala = p_id_sala) THEN
        RAISE EXCEPTION 'Sala % não encontrada.', p_id_sala;
    END IF;

    v_inicio_mes := date_trunc('month', p_mes);
    v_fim_mes    := v_inicio_mes + interval '1 month';
    v_janela_mes := tstzrange(v_inicio_mes, v_fim_mes, '[)');
    v_dias_mes   := EXTRACT(DAY FROM (v_fim_mes - interval '1 day'));

    SELECT count(*)
    INTO v_qtd_reservas
    FROM reservas r
    WHERE r.id_sala = p_id_sala
      AND r.status <> 'CANCELADA'
      AND r.periodo && v_janela_mes;

    RETURN (v_qtd_reservas::numeric / v_dias_mes)::double precision;
END;
$$;

-- ============================================================================
-- 5. VIEWS E MATERIALIZED VIEW
-- ============================================================================

-- View 1: Agenda de salas (Funcionalidade 1)
CREATE OR REPLACE VIEW v_agenda_dia AS
SELECT
    r.id_reserva,
    s.id_sala,
    s.nome_sala,
    u.id_usuario,
    u.nome_usuario,
    lower(r.periodo) AS inicio,
    upper(r.periodo) AS fim,
    (lower(r.periodo) AT TIME ZONE 'America/Sao_Paulo')::date AS dia_reserva,
    r.status
FROM reservas r
JOIN salas s ON s.id_sala = r.id_sala
JOIN usuarios u ON u.id_usuario = r.id_usuario
WHERE r.status = 'ATIVA';

-- View 2: Histórico e reservas de cada usuário
CREATE OR REPLACE VIEW v_reservas_usuario AS
SELECT
    u.id_usuario,
    u.nome_usuario,
    r.id_reserva,
    s.id_sala,
    s.nome_sala,
    lower(r.periodo) AS inicio,
    upper(r.periodo) AS fim,
    r.status
FROM usuarios u
JOIN reservas r ON r.id_usuario = u.id_usuario
JOIN salas s ON s.id_sala = r.id_sala;

-- Materialized View: Relatório mensal de ocupação (Funcionalidade 4)
CREATE MATERIALIZED VIEW mv_ocupacao_mensal AS
SELECT
    s.id_sala,
    s.nome_sala,
    date_trunc('month', lower(r.periodo)) AS mes_referencia,
    count(r.id_reserva) AS total_reservas,
    ROUND(
        (count(r.id_reserva)::numeric / EXTRACT(DAY FROM (date_trunc('month', lower(r.periodo)) + interval '1 month - 1 day')))::numeric,
        4
    ) AS taxa_ocupacao_diaria
FROM salas s
LEFT JOIN reservas r
    ON r.id_sala = s.id_sala
   AND r.status <> 'CANCELADA'
GROUP BY s.id_sala, s.nome_sala, date_trunc('month', lower(r.periodo));

CREATE UNIQUE INDEX idx_mv_ocupacao_mensal_pk
ON mv_ocupacao_mensal (id_sala, mes_referencia);

-- ============================================================================
-- 6. POPULAÇÃO ALEATÓRIA (10.000 RESERVAS)
-- ============================================================================
DO $$
DECLARE
    v_total_reservas INT := 10000;
    v_n_usuarios     INT := 10000 / 3 + 1;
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
    INSERT INTO usuarios (nome_usuario)
    SELECT 'Usuario ' || g || ' - ' || substr(md5(random()::text || g::text), 1, 12)
    FROM generate_series(1, v_n_usuarios) AS g;

    INSERT INTO salas (nome_sala)
    SELECT 'Sala ' || g || ' (' || substr(md5(random()::text || g::text), 1, 8) || ')'
    FROM generate_series(1, v_n_salas) AS g;

    INSERT INTO recursos (nome_recurso)
    SELECT 'Recurso ' || g || ' (' || substr(md5(random()::text || g::text), 1, 8) || ')'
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

        v_inicio := now() + interval '1 hour'
                    + (floor(random() * 365 * 24 * 4) * interval '15 minutes');
        v_fim    := v_inicio
                    + ((1 + floor(random() * 4)) * interval '1 hour');
        v_periodo := tstzrange(v_inicio, v_fim, '[)');

        BEGIN
            INSERT INTO reservas (id_sala, id_usuario, periodo, status)
            VALUES (v_sala_id, v_usuario_id, v_periodo, 'ATIVA');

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

    RAISE NOTICE 'Concluído: % reservas inseridas.', v_inseridas;
END $$;

REFRESH MATERIALIZED VIEW mv_ocupacao_mensal;
ANALYZE;

-- ============================================================================
-- 7. SEGURANÇA E PERMISSÕES (ROLE app_reservas)
-- ============================================================================
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'app_reservas') THEN
        CREATE ROLE app_reservas LOGIN PASSWORD 'senha_segura_app';
    END IF;
END $$;

REVOKE ALL ON ALL TABLES IN SCHEMA public FROM app_reservas;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM app_reservas;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA public FROM app_reservas;

GRANT USAGE ON SCHEMA public TO app_reservas;
GRANT SELECT ON v_agenda_dia, v_reservas_usuario, mv_ocupacao_mensal TO app_reservas;
GRANT EXECUTE ON FUNCTION fn_criar_reserva(INT, INT, TSTZRANGE) TO app_reservas;
GRANT EXECUTE ON FUNCTION fn_cancelar_reserva(INT, INT) TO app_reservas;
GRANT EXECUTE ON FUNCTION taxa_ocupacao(INT, TIMESTAMPTZ) TO app_reservas;