-- All that Grafana can read. facts-setup rebuilds the schema when this file changes.
--
-- Costs are API list prices, not money paid. Phoenix prices a cache write at 1.25 x input, the price for
-- five minutes; Claude Code's main agent writes one-hour entries, which cost 2 x input, hence the 1.6.

create view report.llm_call as
select hour, source, model, whole_turn, subagent, seconds, input_tokens, cache_read_tokens, cache_write_tokens, output_tokens,
  input_tokens + cache_read_tokens + cache_write_tokens as context_tokens,
  input_usd is null and cache_read_usd is null and output_usd is null as unpriced,
  coalesce(input_usd, 0) + coalesce(cache_read_usd, 0) + coalesce(output_usd, 0)
    + coalesce(cache_write_usd, 0) * case when source like 'claude%' then 1.6 else 1 end as usd
from facts.llm_call;

create view report.tool_call as select hour, source, tool, failed, seconds from facts.tool_call;

create view report.agent_hour as select hour, source, turns_started, busy_minutes, max_parallel from facts.agent_hour;

-- What the agents cost, each session once. Claude's transcripts win over Phoenix, which has no subagents;
-- Phoenix fills in pi and any Claude sessions on machines that do not report transcripts.
create view report.agent_cost as
select u.hour, u.source, u.model, u.subagent, u.repo, 'transcripts' as measured_by, u.calls,
  u.input_tokens, u.cache_read_tokens, u.cache_write_5m_tokens + u.cache_write_1h_tokens as cache_write_tokens, u.output_tokens,
  p.model is null as unpriced, c.input_usd, c.cache_read_usd, c.cache_write_usd, c.output_usd,
  c.input_usd + c.cache_read_usd + c.cache_write_usd + c.output_usd as usd, u.host
from facts.claude_usage u left join facts.model_price p using (model)
cross join lateral (select
  coalesce(u.input_tokens * p.input_usd, 0) / 1e6 as input_usd,
  coalesce(u.cache_read_tokens * p.cache_read_usd, 0) / 1e6 as cache_read_usd,
  coalesce(u.cache_write_5m_tokens * p.cache_write_usd + u.cache_write_1h_tokens * 2 * p.input_usd, 0) / 1e6 as cache_write_usd,
  coalesce(u.output_tokens * p.output_usd, 0) / 1e6 as output_usd) c
union all
select l.hour, l.source, l.model, l.subagent, 'not recorded', 'phoenix', 1,
  l.input_tokens, l.cache_read_tokens, l.cache_write_tokens, l.output_tokens,
  l.input_usd is null and l.cache_read_usd is null and l.output_usd is null, c.input_usd, c.cache_read_usd, c.cache_write_usd, c.output_usd,
  c.input_usd + c.cache_read_usd + c.cache_write_usd + c.output_usd, 'not recorded'
from facts.llm_call l
cross join lateral (select
  coalesce(l.input_usd, 0) as input_usd, coalesce(l.cache_read_usd, 0) as cache_read_usd,
  coalesce(l.cache_write_usd, 0) * case when l.source like 'claude%' then 1.6 else 1 end as cache_write_usd,
  coalesce(l.output_usd, 0) as output_usd) c
where l.source not like 'claude%' or not exists (select from facts.claude_usage u where u.session_tail = l.session_tail);

-- The same rule per session and Copenhagen day. Turns and hours always come from Phoenix, so they are
-- empty where it missed the session.
create view report.agent_session as
with t as (
  select (u.hour at time zone 'Europe/Copenhagen')::date as day, u.source, u.session_tail,
    min(u.repo) as repo, count(distinct u.repo) as repos, min(u.host) as host, count(distinct u.host) as hosts,
    sum(u.calls)::int as calls,
    max(u.max_context_tokens) filter (where not u.subagent) as max_context_tokens,
    sum(c.usd) as usd, coalesce(sum(c.usd) filter (where u.subagent), 0) as subagent_usd
  from facts.claude_usage u left join facts.model_price p using (model)
  cross join lateral (select coalesce(u.input_tokens * p.input_usd + u.cache_read_tokens * p.cache_read_usd + u.cache_write_5m_tokens * p.cache_write_usd
    + u.cache_write_1h_tokens * 2 * p.input_usd + u.output_tokens * p.output_usd, 0) / 1e6 as usd) c
  group by 1, 2, 3)
select t.day, t.source, t.session_tail, case when t.repos = 1 then t.repo else 'several' end as repo, 'transcripts' as measured_by,
  s.turns, s.turn_minutes, t.calls, t.max_context_tokens, t.usd, t.subagent_usd,
  case when t.hosts = 1 then t.host else 'several' end as host
from t left join facts.llm_session_day s using (day, source, session_tail)
union all
select s.day, s.source, s.session_tail, 'not recorded', 'phoenix', s.turns, s.turn_minutes, s.cost_rows, s.max_context_tokens,
  s.usd + case when s.source like 'claude%' then 0.6 * s.cache_write_usd else 0 end, null, 'not recorded'
from facts.llm_session_day s
where s.source not like 'claude%' or not exists (select from facts.claude_usage u where u.session_tail = s.session_tail);

-- A load never empties a value, so a row that turned from upgrade into new still has the old file's size.
create view report.media_import as
select hour, case app when 'sonarr' then 'TV' else 'Films' end as library, kind, resolution, bytes,
  case when kind = 'upgrade' then replaced_bytes end as replaced_bytes from facts.media_import;

create view report.library_day as
select day, case app when 'sonarr' then 'TV' else 'Films' end as library, resolution, codec, files, bytes from facts.library_day;

create view report.recycle_day as
select day, case app when 'sonarr' then 'TV' else 'Films' end as library, bytes from facts.recycle_day;

create view report.watch_month as select month, kind, plays, plays_timed, hours, days_watched from facts.watch_month;

create view report.played_day as select day, kind, items, bytes, unplayed_items, unplayed_bytes from facts.played_day;

create view report.cache_day as
select day, added_chunks, added_bytes, pushed_objects, live_chunks, live_bytes, waiting_chunks, waiting_bytes from facts.cache_day;

-- When each table last grew, for "is this still loading?".
create view report.freshness as
select 'agents' as part, max(hour) as newest from facts.agent_hour
union all select 'claude transcripts', max(hour) from facts.claude_usage
union all select 'media', max(day)::timestamp at time zone 'Europe/Copenhagen' from facts.library_day
union all select 'nix cache', max(day)::timestamp at time zone 'Europe/Copenhagen' from facts.cache_day;
