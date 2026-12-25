\set ON_ERROR_STOP 1
\set QUIET 1
select to_regclass('public.chunk') is not null and to_regclass('public.object') is not null as ready \gset
\if :ready
grant select (created_at, state, file_size) on public.chunk to metrics;
grant select (created_at) on public.object to metrics;
\endif
