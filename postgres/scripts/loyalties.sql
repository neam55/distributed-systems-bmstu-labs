-- Схема Loyalty Service.

CREATE TABLE loyalty
(
    id                SERIAL PRIMARY KEY,
    username          VARCHAR(80) NOT NULL UNIQUE,
    reservation_count INT         NOT NULL DEFAULT 0,
    status            VARCHAR(80) NOT NULL DEFAULT 'BRONZE'
        CHECK (status IN ('BRONZE', 'SILVER', 'GOLD')),
    discount          INT         NOT NULL
);

-- Тестовые данные: пользователь приёмочной коллекции с золотым статусом.
CREATE TABLE loyalty_operation
(
    username VARCHAR(80) NOT NULL REFERENCES loyalty (username),
    operation_uid uuid NOT NULL,
    delta INT NOT NULL DEFAULT 0,
    state VARCHAR(20) NOT NULL DEFAULT 'APPLIED' CHECK (state IN ('APPLIED', 'REVERSED')),
    PRIMARY KEY (username, operation_uid)
);

INSERT INTO loyalty (username, reservation_count, status, discount)
VALUES ('Test Max', 25, 'GOLD', 10);

\if :{?app_role}
\else
\set app_role program
\endif
GRANT ALL ON ALL TABLES IN SCHEMA public TO :"app_role";
GRANT ALL ON ALL SEQUENCES IN SCHEMA public TO :"app_role";
