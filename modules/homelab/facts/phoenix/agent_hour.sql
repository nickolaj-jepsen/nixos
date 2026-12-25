-- Minutes of each hour with at least one turn running, and the most at once. A few turns stay open for
-- up to 17 hours, so each is cut at 6.
with turns as (
  select case when p.name in ('claude-code','claude-work','pi') then p.name else 'other' end as source,
    t.start_time as s, least(t.end_time, t.start_time + interval '6 hours') as e
  from traces t join projects p on p.id = t.project_rowid
  where t.start_time >= :'since'::timestamptz - interval '6 hours' and p.name <> 'claude-code-test'),
src as (select source, s, e from turns union all select 'all', s, e from turns),
hrs as (select h from generate_series((select date_trunc('hour', min(s)) from turns), date_trunc('hour', now()), interval '1 hour') h),
cut as (select h, source, greatest(s, h) as s, least(e, h + interval '1 hour') as e, s >= h as started from hrs join src on s < h + interval '1 hour' and e > h),
ev as (select h, source, s as at, 1 as d from cut union all select h, source, e, -1 from cut),
run as (select h, source, at, sum(d) over w as n, lead(at) over (partition by h, source order by at, d) as next_at from ev window w as (partition by h, source order by at, d rows unbounded preceding))
select r.h as hour, r.source, (select count(*) from cut c where c.h = r.h and c.source = r.source and c.started)::int as turns_started,
  round((sum(extract(epoch from next_at - at)) filter (where n > 0) / 60)::numeric, 1) as busy_minutes,
  max(n)::int as max_parallel
from run r where r.h >= :'since'::timestamptz group by 1,2
