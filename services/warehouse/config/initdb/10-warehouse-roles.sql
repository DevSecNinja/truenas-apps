-- Runs once, when warehouse-db initialises an empty data directory.
-- `postgres` stays the local-only superuser. `warehouse` owns the database and
-- every schema; CREATEROLE lets its migrations create the loader and reader
-- roles without the superuser (PostgreSQL 16+ limits it to roles it created).
\set ON_ERROR_STOP on
\getenv owner_password WAREHOUSE_DB_PASSWORD
\getenv exporter_password DW_EXPORTER_PASSWORD

CREATE ROLE warehouse LOGIN NOSUPERUSER NOCREATEDB CREATEROLE NOREPLICATION NOBYPASSRLS
    PASSWORD :'owner_password';
CREATE ROLE dw_exporter LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS
    CONNECTION LIMIT 3 PASSWORD :'exporter_password';
GRANT pg_monitor TO dw_exporter;
ALTER ROLE dw_exporter SET default_transaction_read_only = on;

ALTER DATABASE warehouse OWNER TO warehouse;
REVOKE ALL ON DATABASE warehouse FROM PUBLIC;
GRANT CONNECT ON DATABASE warehouse TO dw_exporter;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
