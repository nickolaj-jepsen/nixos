-- CSV on stdin into facts.:table, as one transaction: a row that is there already is updated.
-- `header match` stops a query whose columns no longer fit the table.
\set ON_ERROR_STOP 1
\set QUIET 1
begin;
select format('create temp table incoming (like facts.%I) on commit drop', :'table') \gexec
\copy incoming from pstdin (format csv, header match)

-- An export of old rows must not undo a newer load: leave its last days, which may be cut short, to the source.
\if :import
select format('delete from incoming where %1$I >= (select max(%1$I) from incoming) - interval ''3 days''', attname)
from pg_attribute where attrelid = format('facts.%I', :'table')::regclass and attname in ('hour', 'day') \gexec
\endif

-- A session can move to another key (a repository gets its name), which would leave the old row to
-- count twice. Each machine's transcripts are complete for its own hours, so replace per (host, hour).
select :'table' = 'claude_usage' as whole_hours \gset
\if :whole_hours
delete from facts.claude_usage where (host, hour) in (select host, hour from incoming);
\endif

-- coalesce: some values are only known on the day itself, and a later load must not empty them.
with columns as (
  select a.attname, a.attnum, a.attnum = any (i.indkey::int2[]) as in_key
  from pg_attribute a join pg_index i on i.indrelid = a.attrelid and i.indisprimary
  where a.attrelid = format('facts.%I', :'table')::regclass and a.attnum > 0 and not a.attisdropped)
select format('insert into facts.%I as old select * from incoming on conflict (%s) do update set %s', :'table',
  string_agg(quote_ident(attname), ', ' order by attnum) filter (where in_key),
  string_agg(format('%1$I = coalesce(excluded.%1$I, old.%1$I)', attname), ', ' order by attnum) filter (where not in_key))
from columns \gexec
select count(*) as loaded from incoming \gset
commit;
\echo :table: :loaded rows
