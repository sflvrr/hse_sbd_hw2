SET search_path TO dz1;


-- Задача 1
WITH purchase_months AS (
    SELECT DISTINCT customer_id,
           date_trunc('month', created_at)::date AS m
    FROM orders
    WHERE status <> 'cancelled'
),
first_month AS (
    SELECT customer_id, min(m) AS cohort
    FROM purchase_months
    GROUP BY customer_id
),
cohort_size AS (
    SELECT cohort, count(*) AS size
    FROM first_month
    GROUP BY cohort
),
activity AS (
    SELECT f.cohort,
           (extract(year  FROM p.m) * 12 + extract(month FROM p.m))
         - (extract(year  FROM f.cohort) * 12 + extract(month FROM f.cohort)) AS k,
           count(*) AS active
    FROM purchase_months p
    JOIN first_month f USING (customer_id)
    GROUP BY 1, 2
),
last_month AS (
    SELECT max(m) AS m FROM purchase_months
),
grid AS (
    SELECT s.cohort, s.size, g.k,
           CASE
               WHEN (s.cohort + make_interval(months => g.k))::date > (SELECT m FROM last_month)
                   THEN NULL
               ELSE round(100.0 * coalesce(a.active, 0) / s.size, 1)
           END AS retention
    FROM cohort_size s
    CROSS JOIN generate_series(0, 6) AS g(k)
    LEFT JOIN activity a ON a.cohort = s.cohort AND a.k = g.k
)
SELECT to_char(cohort, 'YYYY-MM')               AS cohort_month,
       size                                     AS cohort_size,
       max(retention) FILTER (WHERE k = 0)      AS m0,
       max(retention) FILTER (WHERE k = 1)      AS m1,
       max(retention) FILTER (WHERE k = 2)      AS m2,
       max(retention) FILTER (WHERE k = 3)      AS m3,
       max(retention) FILTER (WHERE k = 4)      AS m4,
       max(retention) FILTER (WHERE k = 5)      AS m5,
       max(retention) FILTER (WHERE k = 6)      AS m6
FROM grid
GROUP BY cohort, size
ORDER BY cohort;


-- Задача 2а
WITH steps (step, event_type) AS (
    VALUES (1, 'view'), (2, 'cart'), (3, 'order')
),
per_type AS (
    SELECT event_type, count(DISTINCT customer_id) AS customers
    FROM events
    GROUP BY event_type
)
SELECT s.step,
       s.event_type,
       p.customers,
       round(100.0 * p.customers / lag(p.customers) OVER w, 1)         AS conv_to_prev_pct,
       round(100.0 * p.customers / first_value(p.customers) OVER w, 1) AS conv_to_first_pct
FROM steps s
JOIN per_type p USING (event_type)
WINDOW w AS (ORDER BY s.step)
ORDER BY s.step;

-- Задача 2б
WITH weekly AS (
    SELECT date_trunc('week', created_at)::date                         AS week,
           count(DISTINCT created_at::date)                             AS days_with_events,
           count(DISTINCT customer_id) FILTER (WHERE event_type = 'view')  AS viewers,
           count(DISTINCT customer_id) FILTER (WHERE event_type = 'cart')  AS carters,
           count(DISTINCT customer_id) FILTER (WHERE event_type = 'order') AS buyers
    FROM events
    GROUP BY 1
)
SELECT week,
       days_with_events,
       viewers,
       carters,
       buyers,
       round(100.0 * carters / nullif(viewers, 0), 1) AS view_to_cart_pct,
       round(100.0 * buyers  / nullif(carters, 0), 1) AS cart_to_order_pct,
       round(100.0 * buyers  / nullif(viewers, 0), 1) AS view_to_order_pct
FROM weekly
ORDER BY week;


-- Задача 3а
WITH daily AS (
    SELECT o.created_at::date                 AS day,
           sum(oi.quantity * oi.unit_price)   AS revenue
    FROM orders o
    JOIN order_items oi USING (order_id)
    WHERE o.status <> 'cancelled'
      AND o.created_at >= timestamp '2024-01-01'
      AND o.created_at <  timestamp '2025-01-01'
    GROUP BY 1
),
calendar AS (
    SELECT d::date AS day
    FROM generate_series(date '2024-01-01', date '2024-12-31', interval '1 day') AS d
)
SELECT c.day,
       coalesce(d.revenue, 0.00)                                    AS revenue,
       round(avg(coalesce(d.revenue, 0)) OVER (ORDER BY c.day
                 ROWS BETWEEN 6 PRECEDING AND CURRENT ROW), 2)      AS revenue_ma7,
       sum(coalesce(d.revenue, 0.00)) OVER (PARTITION BY date_trunc('month', c.day)
                 ORDER BY c.day)                                    AS revenue_mtd
FROM calendar c
LEFT JOIN daily d USING (day)
ORDER BY c.day;

-- Задача 3б
WITH cat_month AS (
    SELECT date_trunc('month', o.created_at)::date AS month,
           p.category,
           sum(oi.quantity * oi.unit_price)        AS revenue
    FROM orders o
    JOIN order_items oi USING (order_id)
    JOIN products p     USING (product_id)
    WHERE o.status <> 'cancelled'
    GROUP BY 1, 2
),
ranked AS (
    SELECT month,
           category,
           revenue,
           rank() OVER (PARTITION BY month ORDER BY revenue DESC)        AS place,
           100.0 * revenue / sum(revenue) OVER (PARTITION BY month)      AS share,
           lag(month)   OVER (PARTITION BY category ORDER BY month)      AS prev_month,
           lag(revenue) OVER (PARTITION BY category ORDER BY month)      AS prev_revenue
    FROM cat_month
)
SELECT to_char(month, 'YYYY-MM')   AS month,
       place,
       category,
       revenue,
       round(share, 1)             AS share_pct,
       CASE WHEN prev_month = month - interval '1 month'
            THEN round(100.0 * (revenue - prev_revenue) / prev_revenue, 1)
       END                         AS mom_change_pct
FROM ranked
WHERE place <= 3
ORDER BY month, place;


-- Задача 4
-- До
EXPLAIN (ANALYZE, BUFFERS)
SELECT event_type, count(*)
FROM events
WHERE created_at::date = '2024-12-10'
GROUP BY event_type;

EXPLAIN (ANALYZE, BUFFERS)
SELECT event_id, event_type, product_id, created_at
FROM events
WHERE customer_id = 777
ORDER BY created_at DESC
LIMIT 20;

EXPLAIN (ANALYZE, BUFFERS)
SELECT *
FROM customers
WHERE lower(email) = 'user4242@example.com';

-- Индексы
CREATE INDEX events_created_at_type_idx ON events (created_at, event_type);
CREATE INDEX events_customer_created_idx ON events (customer_id, created_at);
CREATE INDEX customers_lower_email_idx ON customers (lower(email));
VACUUM ANALYZE events;
ANALYZE customers;

-- После
EXPLAIN (ANALYZE, BUFFERS)
SELECT event_type, count(*)
FROM events
WHERE created_at >= timestamp '2024-12-10'
  AND created_at <  timestamp '2024-12-11'
GROUP BY event_type;

EXPLAIN (ANALYZE, BUFFERS)
SELECT event_id, event_type, product_id, created_at
FROM events
WHERE customer_id = 777
ORDER BY created_at DESC
LIMIT 20;

EXPLAIN (ANALYZE, BUFFERS)
SELECT *
FROM customers
WHERE lower(email) = 'user4242@example.com';

-- Вопрос 1
EXPLAIN (ANALYZE, BUFFERS)
SELECT event_type, count(*)
FROM events
WHERE created_at::date = '2024-12-10'
GROUP BY event_type;

-- Вопрос 2
BEGIN;
DROP INDEX events_customer_created_idx;
CREATE INDEX events_customer_idx ON events (customer_id);
ANALYZE events;
EXPLAIN (ANALYZE, BUFFERS)
SELECT event_id, event_type, product_id, created_at
FROM events
WHERE customer_id = 777
ORDER BY created_at DESC
LIMIT 20;
ROLLBACK;

-- Проверка
SELECT event_type, count(*) FROM events
WHERE created_at >= timestamp '2024-12-10' AND created_at < timestamp '2024-12-11'
GROUP BY event_type ORDER BY 1;

SELECT event_id, event_type, product_id, created_at
FROM events WHERE customer_id = 777 ORDER BY created_at DESC LIMIT 20;

SELECT * FROM customers WHERE lower(email) = 'user4242@example.com';


-- Задача 5а
SELECT 50e6 * 120                                       AS bytes_per_day,
       pg_size_pretty((50e6 * 120)::bigint)             AS per_day,
       pg_size_pretty((50e6 * 120 * 396)::bigint)       AS per_13_months,
       round(50e6 * 120 * 396 / 1e12, 2)                AS tb_decimal;

-- Задача 5г
DROP TABLE IF EXISTS events_part;

CREATE TABLE events_part (
    event_id    bigint    NOT NULL,
    customer_id int       NOT NULL,
    event_type  text      NOT NULL CHECK (event_type IN ('view', 'cart', 'order')),
    product_id  int,
    created_at  timestamp NOT NULL,
    PRIMARY KEY (event_id, created_at)
) PARTITION BY RANGE (created_at);

CREATE TABLE events_part_2024_10 PARTITION OF events_part
    FOR VALUES FROM ('2024-10-01') TO ('2024-11-01');
CREATE TABLE events_part_2024_11 PARTITION OF events_part
    FOR VALUES FROM ('2024-11-01') TO ('2024-12-01');
CREATE TABLE events_part_2024_12 PARTITION OF events_part
    FOR VALUES FROM ('2024-12-01') TO ('2025-01-01');

INSERT INTO events_part
SELECT event_id, customer_id, event_type, product_id, created_at
FROM events
ORDER BY created_at;

-- Индексы
CREATE INDEX events_part_customer_created_idx ON events_part (customer_id, created_at);
CREATE INDEX events_part_created_brin ON events_part USING brin (created_at);

VACUUM ANALYZE events_part;

-- Планы
EXPLAIN (ANALYZE, BUFFERS)
SELECT created_at::date                                                 AS day,
       count(DISTINCT customer_id) FILTER (WHERE event_type = 'view')   AS viewers,
       count(DISTINCT customer_id) FILTER (WHERE event_type = 'cart')   AS carters,
       count(DISTINCT customer_id) FILTER (WHERE event_type = 'order')  AS buyers
FROM events_part
WHERE created_at >= timestamp '2024-12-25'
  AND created_at <  timestamp '2025-01-01'
GROUP BY 1
ORDER BY 1;

EXPLAIN (ANALYZE, BUFFERS)
SELECT event_id, event_type, product_id, created_at
FROM events_part
WHERE customer_id = 777
  AND created_at >= timestamp '2024-11-15'
  AND created_at <  timestamp '2024-12-15'
ORDER BY created_at DESC;

-- DELETE
BEGIN;
DO $$
DECLARE t0 timestamptz := clock_timestamp(); n bigint;
BEGIN
    DELETE FROM events_part WHERE created_at < timestamp '2024-11-01';
    GET DIAGNOSTICS n = ROW_COUNT;
    RAISE NOTICE 'DELETE: % rows, % ms', n,
        round(extract(epoch FROM clock_timestamp() - t0)::numeric * 1000, 1);
END $$;
ROLLBACK;

-- DETACH
BEGIN;
DO $$
DECLARE t0 timestamptz := clock_timestamp();
BEGIN
    ALTER TABLE events_part DETACH PARTITION events_part_2024_10;
    DROP TABLE events_part_2024_10;
    RAISE NOTICE 'DETACH + DROP: % ms',
        round(extract(epoch FROM clock_timestamp() - t0)::numeric * 1000, 1);
END $$;
ROLLBACK;

-- Проверка
SELECT tableoid::regclass AS partition, count(*)
FROM events_part
GROUP BY 1
ORDER BY 1;
