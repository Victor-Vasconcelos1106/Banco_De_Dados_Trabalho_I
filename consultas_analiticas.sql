-- ============================================================================
-- CONSULTAS ANALÍTICAS - SISTEMA DE RESERVA DE SALAS E LABORATÓRIOS
-- ============================================================================

-- 1. Salas bem equipadas com mais reservas (JOIN + GROUP BY + HAVING)
SELECT
    s.nome_sala,
    COUNT(DISTINCT sr.id_recurso) AS qtd_recursos,
    COUNT(DISTINCT r.id_reserva) AS total_reservas
FROM salas s
JOIN sala_recurso sr ON sr.id_sala = s.id_sala
JOIN reservas r ON r.id_sala = s.id_sala
WHERE r.status <> 'CANCELADA'
GROUP BY s.id_sala, s.nome_sala
HAVING COUNT(DISTINCT sr.id_recurso) >= 2
   AND COUNT(DISTINCT r.id_reserva) > 30
ORDER BY total_reservas DESC;


-- 2. Ranking de reservas por sala em cada mês (CTE + JOIN + RANK() OVER)
WITH reservas_mes AS (
    SELECT
        date_trunc('month', lower(r.periodo))::date AS mes,
        s.nome_sala,
        COUNT(*) AS total_reservas
    FROM reservas r
    JOIN salas s ON s.id_sala = r.id_sala
    WHERE r.status <> 'CANCELADA'
    GROUP BY 1, 2
)
SELECT
    mes,
    nome_sala,
    total_reservas,
    RANK() OVER (PARTITION BY mes ORDER BY total_reservas DESC) AS rank_mes
FROM reservas_mes
ORDER BY mes, rank_mes;


-- 3. Usuários com mais reservas que a média (Subconsulta + GROUP BY + HAVING)
SELECT
    u.nome_usuario,
    COUNT(r.id_reserva) AS qtd_reservas
FROM usuarios u
JOIN reservas r ON r.id_usuario = u.id_usuario
WHERE r.status <> 'CANCELADA'
GROUP BY u.id_usuario, u.nome_usuario
HAVING COUNT(r.id_reserva) > (
    SELECT AVG(cnt)
    FROM (
        SELECT COUNT(*) AS cnt
        FROM reservas
        WHERE status <> 'CANCELADA'
        GROUP BY id_usuario
    ) sub
)
ORDER BY qtd_reservas DESC;


-- 4. Recursos mais presentes em salas reservadas (JOIN + GROUP BY + DENSE_RANK())
SELECT
    rec.nome_recurso,
    COUNT(DISTINCT sr.id_sala) AS qtd_salas,
    COUNT(r.id_reserva) AS total_reservas,
    DENSE_RANK() OVER (ORDER BY COUNT(r.id_reserva) DESC) AS rank_uso
FROM recursos rec
JOIN sala_recurso sr ON sr.id_recurso = rec.id_recurso
LEFT JOIN reservas r
    ON r.id_sala = sr.id_sala
   AND r.status <> 'CANCELADA'
GROUP BY rec.id_recurso, rec.nome_recurso
HAVING COUNT(DISTINCT sr.id_sala) >= 3
ORDER BY total_reservas DESC;


-- 5. Volume de reservas por hora do dia (CTE + GROUP BY + SUM() OVER)
WITH por_hora AS (
    SELECT
        EXTRACT(HOUR FROM (lower(periodo) AT TIME ZONE 'America/Sao_Paulo'))::int AS hora,
        COUNT(*) AS qtd_reservas
    FROM reservas
    WHERE status <> 'CANCELADA'
    GROUP BY 1
)
SELECT
    hora,
    qtd_reservas,
    SUM(qtd_reservas) OVER (ORDER BY hora) AS acumulado_dia
FROM por_hora
ORDER BY hora;
