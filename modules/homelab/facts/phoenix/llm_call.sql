-- One row per model call. `seconds` is the wait for the answer: Claude's spans only cover the streaming,
-- so there it counts from the end of the step before. Never reads `attributes`, where the text is.
with e as (
  select s.id, s.trace_rowid, s.span_kind, s.name, s.start_time, s.end_time, t.start_time as turn_start, p.name as prj, ps.session_id,
    max(s.end_time) filter (where s.name !~ '^Turn ') over (partition by s.trace_rowid order by s.start_time, s.id rows between unbounded preceding and 1 preceding) as prev_end
  from spans s join traces t on t.id = s.trace_rowid join projects p on p.id = t.project_rowid
  left join project_sessions ps on ps.id = t.project_session_rowid
  where s.span_kind in ('LLM','TOOL') and p.name <> 'claude-code-test'
    and t.start_time >= :'since'::timestamptz)
select c.span_rowid as span_id,
  date_trunc('hour', c.span_start_time) as hour,
  case when e.prj in ('claude-code','claude-work','pi') then e.prj else 'other' end as source,
  case when e.session_id ~ '[0-9a-f]{12}$' then right(e.session_id, 12) end as session_tail,
  -- A name that breaks the table's CHECK would stop the whole load.
  case when m.name is null then 'unpriced' when m.name ~ '^[a-z0-9][a-z0-9./-]{1,59}$' then m.name else 'other-model' end as model,
  e.name ~ '^Turn ' as whole_turn,
  e.name like 'llm-generation [subagent]%' as subagent,
  case when e.name ~ '^Turn ' then null
       when e.prj like 'claude%' then case when coalesce(e.prev_end, e.turn_start) <= e.start_time then round(extract(epoch from e.end_time - coalesce(e.prev_end, e.turn_start))::numeric, 2) end
       else round(extract(epoch from e.end_time - e.start_time)::numeric, 2) end as seconds,
  coalesce(d.i,0)::int as input_tokens, coalesce(d.cr,0)::int as cache_read_tokens, coalesce(d.cw,0)::int as cache_write_tokens, coalesce(d.o,0)::int as output_tokens,
  round(d.iu::numeric,6) as input_usd, round(d.cru::numeric,6) as cache_read_usd, round(d.cwu::numeric,6) as cache_write_usd, round(d.ou::numeric,6) as output_usd
from e
join span_costs c on c.span_rowid = e.id
left join generative_models m on m.id = c.model_id
left join lateral (
  select sum(tokens) filter (where token_type='input') i, sum(cost) filter (where token_type='input') iu,
         sum(tokens) filter (where token_type='cache_read') cr, sum(cost) filter (where token_type='cache_read') cru,
         sum(tokens) filter (where token_type='cache_write') cw, sum(cost) filter (where token_type='cache_write') cwu,
         sum(tokens) filter (where token_type in ('output','reasoning')) o, sum(cost) filter (where token_type in ('output','reasoning')) ou
  from span_cost_details x where x.span_cost_id = c.id) d on true
