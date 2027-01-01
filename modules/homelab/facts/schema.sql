-- Totals only, and text cannot get in: every text column has a fixed list or a strict pattern. The
-- readers are outside the house (Grafana Cloud), and they only see the views in views.sql.
-- Times are cut to the hour, sessions to 12 characters.
create schema if not exists facts;

-- From Phoenix, which forgets after 30 days. span_id is its row number: there so that a second load
-- updates instead of doubling.
create table if not exists facts.llm_call (
  span_id bigint not null,
  hour timestamptz not null check (hour = date_trunc('hour', hour)),
  source text not null check (source in ('claude-code','claude-work','pi','other')),
  session_tail text check (session_tail ~ '^[0-9a-f]{12}$'),
  model text not null check (model ~ '^[a-z0-9][a-z0-9./-]{1,59}$'),
  whole_turn boolean not null, subagent boolean not null, seconds numeric(10,2),
  input_tokens int not null, cache_read_tokens int not null, cache_write_tokens int not null, output_tokens int not null,
  input_usd numeric(12,6), cache_read_usd numeric(12,6), cache_write_usd numeric(12,6), output_usd numeric(12,6),
  primary key (span_id, hour));
create index if not exists llm_call_hour on facts.llm_call (hour);

create table if not exists facts.tool_call (
  span_id bigint not null,
  hour timestamptz not null check (hour = date_trunc('hour', hour)),
  source text not null check (source in ('claude-code','claude-work','pi','other')),
  tool text not null check (tool in ('Bash','Read','Write','Edit','Search files','Code mode','Start agent','Wait for agent','Message agent','Background job','Web','Ask the user','Worktree','Skill','Tool search','To-do list','MCP browser','MCP Grafana','MCP artifacts','MCP other','Other')),
  failed boolean not null, seconds numeric(10,2) not null,
  primary key (span_id, hour));
create index if not exists tool_call_hour on facts.tool_call (hour);

create table if not exists facts.agent_hour (
  hour timestamptz not null check (hour = date_trunc('hour', hour)),
  source text not null check (source in ('all','claude-code','claude-work','pi','other')),
  turns_started int not null, busy_minutes numeric(4,1) not null check (busy_minutes between 0 and 60), max_parallel int not null,
  primary key (hour, source));

create table if not exists facts.llm_session_day (
  day date not null,
  source text not null check (source in ('claude-code','claude-work','pi','other')),
  session_tail text not null check (session_tail ~ '^[0-9a-f]{12}$'),
  turns int not null, turn_minutes numeric(8,1) not null, cost_rows int not null, unpriced_rows int not null,
  tokens bigint not null, max_context_tokens int, usd numeric(12,6) not null, cache_write_usd numeric(12,6) not null,
  primary key (day, source, session_tail));

create table if not exists facts.model_price (
  model text primary key check (model ~ '^claude-[a-z0-9.-]{1,52}$'),
  input_usd numeric(12,6) not null, cache_read_usd numeric(12,6), cache_write_usd numeric(12,6), output_usd numeric(12,6) not null);

-- From reporting machines' transcripts (pkgs/claude-usage): the only place that counts Claude's subagents.
create table if not exists facts.claude_usage (
  host text not null check (host ~ '^[a-z0-9][a-z0-9._-]{0,39}$'),
  hour timestamptz not null check (hour = date_trunc('hour', hour)),
  source text not null check (source in ('claude-code','claude-work')),
  session_tail text not null check (session_tail ~ '^[0-9a-f]{12}$'),
  repo text not null check (repo ~ '^[a-z0-9][a-z0-9._-]{0,39}$'),
  model text not null check (model ~ '^[a-z0-9][a-z0-9./-]{1,59}$'),
  subagent boolean not null, calls int not null,
  input_tokens bigint not null, cache_read_tokens bigint not null, cache_write_5m_tokens bigint not null,
  cache_write_1h_tokens bigint not null, output_tokens bigint not null, max_context_tokens int not null,
  primary key (host, hour, source, session_tail, repo, model, subagent));
-- Existing installs ran single-host (desktop) before `host` was added; migrate in place once.
do $$
begin
  if not exists (
    select 1 from information_schema.columns
    where table_schema = 'facts' and table_name = 'claude_usage' and column_name = 'host'
  ) then
    alter table facts.claude_usage
      add column host text not null default 'desktop' check (host ~ '^[a-z0-9][a-z0-9._-]{0,39}$');
    alter table facts.claude_usage alter column host drop default;
    alter table facts.claude_usage drop constraint claude_usage_pkey;
    alter table facts.claude_usage add primary key (host, hour, source, session_tail, repo, model, subagent);
  end if;
end $$;
create index if not exists claude_usage_session on facts.claude_usage (session_tail);
create index if not exists claude_usage_host_hour on facts.claude_usage (host, hour);

-- From the nightly dumps.
create table if not exists facts.media_import (
  app text not null check (app in ('sonarr','radarr')), event_id int not null,
  hour timestamptz not null check (hour = date_trunc('hour', hour)),
  kind text not null check (kind in ('new','upgrade')),
  resolution text not null check (resolution in ('2160p','1080p','720p','SD','unknown')),
  bytes bigint, replaced_bytes bigint,
  primary key (app, event_id));
create index if not exists media_import_hour on facts.media_import (hour);

create table if not exists facts.library_day (
  day date not null, app text not null check (app in ('sonarr','radarr')),
  resolution text not null check (resolution in ('2160p','1080p','720p','SD','unknown')),
  codec text not null check (codec in ('H.264','H.265','AV1','older','unknown')),
  files int not null, bytes bigint not null,
  primary key (day, app, resolution, codec));

create table if not exists facts.recycle_day (
  day date not null, app text not null check (app in ('sonarr','radarr')), bytes bigint not null,
  primary key (day, app));

-- No account column: with this few accounts a count for each one would be a person.
create table if not exists facts.watch_month (
  month date not null, kind text not null check (kind in ('film','episode','gone')),
  plays int not null, plays_timed int not null, hours numeric(7,2) not null, days_watched int not null,
  primary key (month, kind));

create table if not exists facts.played_day (
  day date not null, kind text not null check (kind in ('film','episode')),
  items int not null, bytes bigint not null, unplayed_items int not null, unplayed_bytes bigint not null,
  primary key (day, kind));

-- From atticd. The last four are only known for the day of the load.
create table if not exists facts.cache_day (
  day date primary key, added_chunks int not null, added_bytes bigint not null, pushed_objects int not null,
  live_chunks int, live_bytes bigint, waiting_chunks int, waiting_bytes bigint);
