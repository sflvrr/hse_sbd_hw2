-- ============================================================
--  Системы баз данных. ДЗ 1. Учебная база
--  Создаёт схему dz1 в текущей базе (например, shop) и заполняет её.
--  Запуск: psql -U postgres -d shop -f dz1_data.sql
--          или выполнить файл целиком в DBeaver (Execute script, Alt+X)
-- ============================================================

DROP SCHEMA IF EXISTS dz1 CASCADE;
CREATE SCHEMA dz1;
SET search_path TO dz1;

-- Детерминированное псевдослучайное число в [0, 1) по номеру строки и «соли»
CREATE FUNCTION dz1.rnd(i bigint, salt int) RETURNS double precision
LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
    SELECT (hashint8extended(i, salt) & 4503599627370495)::float8 / 4503599627370496.0
$$;

CREATE TABLE customers (
    customer_id int PRIMARY KEY,
    name        text NOT NULL,
    email       text NOT NULL UNIQUE,
    city        text,
    created_at  date NOT NULL
);

CREATE TABLE products (
    product_id int PRIMARY KEY,
    name       text NOT NULL,
    category   text NOT NULL,
    price      numeric(10, 2) NOT NULL CHECK (price > 0)
);

CREATE TABLE orders (
    order_id    int PRIMARY KEY,
    customer_id int NOT NULL REFERENCES customers (customer_id),
    status      text NOT NULL CHECK (status IN ('new', 'paid', 'shipped', 'cancelled')),
    created_at  timestamp NOT NULL      -- московское время, без часового пояса
);

CREATE TABLE order_items (
    order_id   int NOT NULL REFERENCES orders (order_id),
    product_id int NOT NULL REFERENCES products (product_id),
    quantity   int NOT NULL CHECK (quantity > 0),
    unit_price numeric(10, 2) NOT NULL,
    PRIMARY KEY (order_id, product_id)
);

CREATE TABLE events (
    event_id    bigint PRIMARY KEY,
    customer_id int  NOT NULL REFERENCES customers (customer_id),
    event_type  text NOT NULL CHECK (event_type IN ('view', 'cart', 'order')),
    product_id  int  REFERENCES products (product_id),
    created_at  timestamp NOT NULL      -- московское время, без часового пояса
);

SET max_parallel_workers_per_gather = 0;

-- 50 000 клиентов, регистрация в 2023-2024 годах
INSERT INTO customers
SELECT i,
       'Клиент ' || i,
       'user' || i || '@example.com',
       CASE WHEN rnd(i, 2) < 0.05 THEN NULL
            ELSE (ARRAY['Москва', 'Москва', 'Москва', 'Санкт-Петербург', 'Санкт-Петербург',
                        'Новосибирск', 'Екатеринбург', 'Казань', 'Нижний Новгород', 'Самара'])
                 [1 + floor(rnd(i, 3) * 10)::int]
       END,
       date '2023-01-01' + floor(rnd(i, 1) * 731)::int
FROM generate_series(1, 50000) AS i;

-- 1 000 товаров в 8 категориях
INSERT INTO products
SELECT i,
       c.category || ', товар ' || i,
       c.category,
       round((c.lo + (c.hi - c.lo) * rnd(i, 11) ^ 2)::numeric, -1) + 90
FROM generate_series(1, 1000) AS i
CROSS JOIN LATERAL (
    SELECT * FROM (VALUES
        (0, 'Электроника', 3000, 150000), (1, 'Аксессуары', 300, 8000),
        (2, 'Книги', 300, 3000),          (3, 'Продукты', 100, 2500),
        (4, 'Одежда', 800, 15000),        (5, 'Дом', 300, 20000),
        (6, 'Спорт', 500, 30000),         (7, 'Красота', 200, 6000)
    ) AS v (k, category, lo, hi)
    WHERE v.k = floor(rnd(i, 10) * 8)::int
) c;

-- около 300 000 заказов за 2024 год;
-- у каждого клиента есть период активности, после которого он перестаёт покупать
INSERT INTO orders
SELECT row_number() OVER (ORDER BY i), customer_id, status, created_at
FROM (
    SELECT i,
           c.customer_id,
           CASE WHEN rnd(i, 22) < 0.15 THEN 'cancelled'
                WHEN rnd(i, 22) < 0.22 THEN 'paid'
                WHEN rnd(i, 22) < 0.27 THEN 'new'
                ELSE 'shipped' END AS status,
           -- 15 июня 2024 сбой: заказов нет, они сдвинуты на 16 июня
           CASE WHEN t::date = date '2024-06-15' THEN t + interval '1 day' ELSE t END AS created_at
    FROM generate_series(1, 420000) AS i
    CROSS JOIN LATERAL (SELECT 1 + floor(rnd(i, 20) ^ 1.7 * 45000)::int AS customer_id) c0
    JOIN customers c ON c.customer_id = c0.customer_id
    CROSS JOIN LATERAL (
        SELECT greatest(c.created_at, date '2024-01-01')
                   + floor(rnd(c.customer_id, 6) * 150)::int AS s,
               1 + (-ln(1 - rnd(c.customer_id, 5)) * 150) AS life
    ) a
    CROSS JOIN LATERAL (
        SELECT a.s::timestamp + a.life * rnd(i, 21) * interval '1 day' AS t
    ) tt
) o
WHERE created_at < timestamp '2025-01-01';

-- позиции заказов: от 1 до 4 разных товаров в заказе
INSERT INTO order_items
SELECT o.order_id,
       1 + (p0 + k * 337) % 1000,
       1 + floor(rnd(o.order_id * 10 + k, 32) ^ 3 * 3)::int,
       p.price
FROM orders o
CROSS JOIN LATERAL (SELECT floor(rnd(o.order_id, 30) ^ 2 * 1000)::int AS p0,
                           1 + floor(rnd(o.order_id, 31) ^ 1.5 * 4)::int AS n) x
CROSS JOIN LATERAL generate_series(0, x.n - 1) AS k
JOIN products p ON p.product_id = 1 + (p0 + k * 337) % 1000;

-- журнал событий за октябрь-декабрь 2024: 400 000 визитов, около 2,2 млн событий
INSERT INTO events
SELECT row_number() OVER (ORDER BY sid, j), customer_id, event_type, product_id, created_at
FROM (
    SELECT sid, j, customer_id, event_type, product_id,
           started + sum(gap) OVER (PARTITION BY sid ORDER BY j) * interval '1 second' AS created_at
    FROM (
        SELECT s.sid, j, s.customer_id, s.started,
               CASE WHEN j = s.k AND s.has_order THEN 'order'
                    WHEN j = s.k - (s.has_order AND s.has_cart)::int AND s.has_cart THEN 'cart'
                    ELSE 'view' END AS event_type,
               CASE WHEN j = s.k AND s.has_order THEN NULL
                    ELSE 1 + floor(rnd(s.sid * 16 + j, 45) ^ 2 * 1000)::int END AS product_id,
               CASE WHEN j = 1 THEN 0
                    ELSE 20 + floor(rnd(s.sid * 16 + j, 46) ^ 2 * 900)
                            + floor(rnd(s.sid * 16 + j, 47) ^ 30 * 3600) END AS gap
        FROM (
            SELECT sid,
                   1 + floor(rnd(sid, 40) ^ 1.6 * 48000)::int AS customer_id,
                   timestamp '2024-10-01' + floor(rnd(sid, 41) * 92) * interval '1 day'
                       + interval '1 second' * floor(28800 + rnd(sid, 42) * 50400) AS started,
                   3 + floor(rnd(sid, 43) * 6)::int AS k,
                   rnd(sid, 44) < 0.33 AS has_cart,
                   (rnd(sid, 44) < 0.33 AND rnd(sid, 48) < 0.42) OR rnd(sid, 49) < 0.03 AS has_order
            FROM generate_series(1, 400000) AS sid
        ) s
        CROSS JOIN LATERAL generate_series(1, s.k) AS j
    ) g
) e
WHERE created_at < timestamp '2025-01-01';

RESET max_parallel_workers_per_gather;
DROP FUNCTION dz1.rnd(bigint, int);
ANALYZE customers, products, orders, order_items, events;

-- Проверка: должно получиться 50000, 1000, 300000, 750383, 2000000
SELECT (SELECT count(*) FROM customers)   AS customers,
       (SELECT count(*) FROM products)    AS products,
       (SELECT count(*) FROM orders)      AS orders,
       (SELECT count(*) FROM order_items) AS order_items,
       (SELECT count(*) FROM events)      AS events;
