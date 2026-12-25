-- US dollars per million tokens. Only Claude's: a pi call carries its own cost.
select m.name as model,
  round((max(p.base_rate) filter (where p.token_type = 'input') * 1e6)::numeric, 6) as input_usd,
  round((max(p.base_rate) filter (where p.token_type = 'cache_read') * 1e6)::numeric, 6) as cache_read_usd,
  round((max(p.base_rate) filter (where p.token_type = 'cache_write') * 1e6)::numeric, 6) as cache_write_usd,
  round((max(p.base_rate) filter (where p.token_type = 'output') * 1e6)::numeric, 6) as output_usd
from generative_models m join token_prices p on p.model_id = m.id
where m.name ~ '^claude-[a-z0-9.-]{1,52}$' and m.deleted_at is null
  -- A price the user sets in Phoenix wins over the built-in one of the same name.
  and not exists (select from generative_models o where o.name = m.name and o.deleted_at is null and (o.is_built_in, -o.id) < (m.is_built_in, -m.id))
group by 1
having bool_or(p.token_type = 'input') and bool_or(p.token_type = 'output')
