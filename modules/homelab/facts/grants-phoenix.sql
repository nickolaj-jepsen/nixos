-- Columns, not tables: the prompts and answers are in spans.attributes and spans.events.
-- Phoenix makes its tables on its first start, and a migration may make one anew.
\set ON_ERROR_STOP 1
\set QUIET 1
select to_regclass('public.token_prices') is not null as ready \gset
\if :ready
grant select (id, trace_rowid, name, span_kind, start_time, end_time, status_code) on public.spans to metrics;
grant select (id, project_rowid, project_session_rowid, start_time, end_time) on public.traces to metrics;
grant select (id, name) on public.projects to metrics;
grant select (id, session_id) on public.project_sessions to metrics;
grant select (id, span_rowid, trace_rowid, model_id, span_start_time, total_cost, total_tokens, prompt_tokens) on public.span_costs to metrics;
grant select (span_cost_id, token_type, tokens, cost) on public.span_cost_details to metrics;
grant select (id, name, is_built_in, deleted_at) on public.generative_models to metrics;
grant select (model_id, token_type, base_rate) on public.token_prices to metrics;
\endif
