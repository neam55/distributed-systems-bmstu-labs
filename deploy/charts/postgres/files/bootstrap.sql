\set ON_ERROR_STOP on
\getenv reservation_password RESERVATION_DB_PASSWORD
\getenv payment_password PAYMENT_DB_PASSWORD
\getenv loyalty_password LOYALTY_DB_PASSWORD

CREATE ROLE reservation_app LOGIN PASSWORD :'reservation_password';
CREATE ROLE payment_app LOGIN PASSWORD :'payment_password';
CREATE ROLE loyalty_app LOGIN PASSWORD :'loyalty_password';

CREATE DATABASE reservations;
CREATE DATABASE payments;
CREATE DATABASE loyalties;

REVOKE CONNECT ON DATABASE postgres, template1, reservations, payments, loyalties FROM PUBLIC;
GRANT CONNECT ON DATABASE reservations TO reservation_app;
GRANT CONNECT ON DATABASE payments TO payment_app;
GRANT CONNECT ON DATABASE loyalties TO loyalty_app;

\connect reservations
\set app_role reservation_app
\ir schemas/reservations.sql

\connect payments
\set app_role payment_app
\ir schemas/payments.sql

\connect loyalties
\set app_role loyalty_app
\ir schemas/loyalties.sql

\connect postgres
CREATE TABLE lab04_bootstrap_ready (ready boolean NOT NULL);
