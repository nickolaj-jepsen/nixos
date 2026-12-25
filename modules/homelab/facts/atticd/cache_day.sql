-- What was pushed each day, and for today what is in use (V) and waiting for garbage collection (D).
-- A day without a push has a row too, or a quiet week would look like a loader that stopped.
with days as (
  select d::date as day, d::date = (now() at time zone 'Europe/Copenhagen')::date as today
  from generate_series((:'since'::timestamptz at time zone 'Europe/Copenhagen')::date, (now() at time zone 'Europe/Copenhagen')::date, interval '1 day') d),
c as (
  select count(*) filter (where state='V') as live_chunks, coalesce(sum(file_size) filter (where state='V'), 0) as live_bytes,
         count(*) filter (where state='D') as waiting_chunks, coalesce(sum(file_size) filter (where state='D'), 0) as waiting_bytes
  from chunk),
a as (select (created_at at time zone 'Europe/Copenhagen')::date as day, count(*) as added_chunks, sum(file_size) as added_bytes from chunk
      where created_at >= date_trunc('day', :'since'::timestamptz, 'Europe/Copenhagen') group by 1),
o as (select (created_at at time zone 'Europe/Copenhagen')::date as day, count(*) as pushed_objects from object
      where created_at >= date_trunc('day', :'since'::timestamptz, 'Europe/Copenhagen') group by 1)
select day, coalesce(a.added_chunks,0)::int as added_chunks, coalesce(a.added_bytes,0)::bigint as added_bytes, coalesce(o.pushed_objects,0)::int as pushed_objects,
  case when today then c.live_chunks end::int as live_chunks, case when today then c.live_bytes end::bigint as live_bytes,
  case when today then c.waiting_chunks end::int as waiting_chunks, case when today then c.waiting_bytes end::bigint as waiting_bytes
from days left join a using (day) left join o using (day) cross join c order by 1
