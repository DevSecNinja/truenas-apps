-- Runs on every deploy (warehouse-db-roles) as the `warehouse` owner, which
-- created these roles and so may alter them (PostgreSQL 16+). Idempotent:
-- creates missing roles and re-applies passwords, limits and settings.
\set ON_ERROR_STOP on
\getenv mcp_password DW_MCP_PASSWORD

-- Read-only workstation role behind the mTLS route. pg_hba.conf admits it
-- only from Traefik. It gets SELECT on curated views from the loader layers;
-- it never owns objects or receives write grants.
SELECT 'CREATE ROLE dw_mcp LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS'
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'dw_mcp')
\gexec
-- Only a superuser may restate SUPERUSER, REPLICATION or BYPASSRLS (and only
-- a CREATEDB role CREATEDB), so creation-time attributes are not repeated.
ALTER ROLE dw_mcp LOGIN NOCREATEROLE CONNECTION LIMIT 5 PASSWORD :'mcp_password';
ALTER ROLE dw_mcp SET default_transaction_read_only = on;
ALTER ROLE dw_mcp SET statement_timeout = '30s';
ALTER ROLE dw_mcp SET idle_in_transaction_session_timeout = '60s';
GRANT CONNECT ON DATABASE warehouse TO dw_mcp;
