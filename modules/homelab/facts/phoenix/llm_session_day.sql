-- Twelve characters tell all sessions apart and find the transcript on the machine that has it. The
-- first eight do not: pi's ids start with the time.
-- Copenhagen days: `(x at time zone ...)::date`. date_trunc(...)::date gives the day before, as this session is in UTC.
select (t.start_time at time zone 'Europe/Copenhagen')::date as day,
  case p.name when 'claude-code' then 'claude-code' when 'claude-work' then 'claude-work' when 'pi' then 'pi' else 'other' end as source,
  right(ps.session_id, 12) as session_tail,
  count(*)::int as turns,
  round((sum(least(extract(epoch from t.end_time - t.start_time), 21600))/60)::numeric, 1) as turn_minutes,
  coalesce(sum(c.rows_),0)::int as cost_rows,
  coalesce(sum(c.unpriced),0)::int as unpriced_rows,
  coalesce(sum(c.tokens),0)::bigint as tokens,
  max(c.max_context)::int as max_context_tokens,
  round(coalesce(sum(c.usd),0)::numeric, 6) as usd,
  round(coalesce(sum(c.cw_usd),0)::numeric, 6) as cache_write_usd
from traces t
join projects p on p.id = t.project_rowid
join project_sessions ps on ps.id = t.project_session_rowid
left join lateral (
  select count(*) rows_, count(*) filter (where sc.total_cost is null) unpriced,
    sum(sc.total_tokens) tokens, sum(sc.total_cost) usd,
    max(sc.prompt_tokens) filter (where s.name !~ '^Turn ') max_context,
    sum((select sum(d.cost) from span_cost_details d where d.span_cost_id = sc.id and d.token_type = 'cache_write')) cw_usd
  from span_costs sc join spans s on s.id = sc.span_rowid where sc.trace_rowid = t.id) c on true
where t.start_time >= date_trunc('day', :'since'::timestamptz, 'Europe/Copenhagen')
  and p.name <> 'claude-code-test'
  and ps.session_id ~ '[0-9a-f]{12}$'
group by 1,2,3
