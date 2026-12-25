-- What was pushed each day, and for today what is in use (V) and waiting for garbage collection (D).
with c as (
  select count(*) filter (where state='V') as live_chunks, sum(file_size) filter (where state='V') as live_bytes,
         count(*) filter (where state='D') as waiting_chunks, sum(file_size) filter (where state='D') as waiting_bytes
  from chunk),
a as (select (created_at at time zone 'Europe/Copenhagen')::date as day, count(*) as added_chunks, sum(file_size) as added_bytes from chunk
      where created_at >= date_trunc('day', :'since'::timestamptz, 'Europe/Copenhagen') group by 1),
o as (select (created_at at time zone 'Europe/Copenhagen')::date as day, count(*) as pushed_objects from object
      where created_at >= date_trunc('day', :'since'::timestamptz, 'Europe/Copenhagen') group by 1)
select a.day, a.added_chunks::int, a.added_bytes::bigint, coalesce(o.pushed_objects,0)::int as pushed_objects,
  case when a.day = (now() at time zone 'Europe/Copenhagen')::date then c.live_chunks end::int as live_chunks,
  case when a.day = (now() at time zone 'Europe/Copenhagen')::date then c.live_bytes end::bigint as live_bytes,
  case when a.day = (now() at time zone 'Europe/Copenhagen')::date then c.waiting_chunks end::int as waiting_chunks,
  case when a.day = (now() at time zone 'Europe/Copenhagen')::date then c.waiting_bytes end::bigint as waiting_bytes
from a left join o using (day) cross join c order by 1
