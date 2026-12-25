-- Run as postgres on `metrics` before every load. Everything here can be repeated.
\set ON_ERROR_STOP 1
\set QUIET 1
set client_min_messages = warning;

revoke connect, temporary on database metrics from public;
grant connect on database metrics to grafana_reader;

-- A row that fails a check would be printed to the log, and from there to Loki.
alter role metrics set log_error_verbosity = terse;
alter role metrics set statement_timeout = '2min';

-- The password travels to Grafana Cloud, so what it opens is small: the views, a few seconds at a time.
alter role grafana_reader with login noinherit connection limit 8;
alter role grafana_reader set default_transaction_read_only = on;
alter role grafana_reader set statement_timeout = '15s';
alter role grafana_reader set temp_file_limit = '256MB';
alter role grafana_reader set search_path = report;
-- In backquotes, not with -v: a process list shows arguments to every user.
\set password `cat "$READER_PASSWORD_FILE"`
select format('alter role grafana_reader with password %L', :'password') \gexec

-- Large objects are the one thing any role may write in a database it can enter.
select format('revoke execute on function %s from public', oid::regprocedure)
from pg_proc where pronamespace = 'pg_catalog'::regnamespace and proname ~ '^(lo_(create|creat|from_bytea|put|unlink|truncate|truncate64|open)|lowrite)$' \gexec

set role metrics;
\ir schema.sql

select obj_description(to_regnamespace('report'), 'pg_namespace') is distinct from :'version' as changed \gset
\if :changed
begin;
drop schema if exists report cascade;
create schema report;
\ir views.sql
grant usage on schema report to grafana_reader;
grant select on all tables in schema report to grafana_reader;
select format('comment on schema report is %L', :'version') \gexec
commit;
\endif
