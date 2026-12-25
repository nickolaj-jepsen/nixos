-- One row per tool call. A span's name also holds the call's arguments, so only names on this list pass;
-- cutting the arguments off would still let an unknown tool or an internal MCP server through.
-- Claude's subagent starts are spans of kind AGENT, not TOOL.
with allowed(raw, shown) as (values
  ('Bash','Bash'),('bash','Bash'),('Read','Read'),('read','Read'),('Write','Write'),('write','Write'),('Edit','Edit'),('edit','Edit'),
  ('NotebookEdit','Edit'),('grep','Search files'),('find','Search files'),('ls','Search files'),('Grep','Search files'),('Glob','Search files'),
  ('codemode','Code mode'),('execute_tool bash','Code mode'),
  ('Agent','Start agent'),('agent_spawn','Start agent'),('subagent','Start agent'),('Workflow','Start agent'),
  ('agent_wait','Wait for agent'),('get_subagent_result','Wait for agent'),
  ('agent_send','Message agent'),('steer_subagent','Message agent'),('SendMessage','Message agent'),('send_message','Message agent'),
  ('bg_run','Background job'),('bg_wait','Background job'),('bg_status','Background job'),('bg_stop','Background job'),('TaskStop','Background job'),
  ('WebSearch','Web'),('WebFetch','Web'),('exa_search','Web'),('exa_fetch','Web'),
  ('AskUserQuestion','Ask the user'),('ask_user_question','Ask the user'),
  ('EnterWorktree','Worktree'),('ExitWorktree','Worktree'),('enter_worktree','Worktree'),('exit_worktree','Worktree'),
  ('Skill','Skill'),('ToolSearch','Tool search'),('todo','To-do list')),
raw as (
  select s.id, s.start_time, s.status_code, extract(epoch from s.end_time - s.start_time) as secs, p.name as prj,
    split_part(regexp_replace(s.name, ' \(failed\)$', ''), ' [', 1) as r
  from spans s join traces t on t.id = s.trace_rowid join projects p on p.id = t.project_rowid
  where (s.span_kind = 'TOOL' or (s.span_kind = 'AGENT' and s.name = 'Agent'))
    and s.start_time >= :'since'::timestamptz and p.name <> 'claude-code-test')
select raw.id as span_id, date_trunc('hour', start_time) as hour,
  case when prj in ('claude-code','claude-work','pi') then prj else 'other' end as source,
  coalesce(a.shown,
    case when r ~ '^mcp__claude-in-chrome__' then 'MCP browser'
         when r ~ '^mcp__(plugin_hm_)?grafana__' then 'MCP Grafana'
         when r ~ '^mcp__claude-artifacts__' then 'MCP artifacts'
         when r ~ '^mcp__' then 'MCP other' else 'Other' end) as tool,
  status_code = 'ERROR' as failed,
  round(secs::numeric, 2) as seconds
from raw left join allowed a on a.raw = raw.r
