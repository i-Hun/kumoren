-- Pages of these scopes whose title or current statements hold every word.
-- `$2` is the agent whose section counts, `$3` whether every section does.
select p.id, p.scope, p.kind, p.agent, p.title, p.version,
  p.confirmed_at at time zone 'utc' as confirmed_at
from wiki.page p
where not p.deleted and p.title <> ''
  and p.scope = any($1::text[])
  and ($3::boolean or p.agent in ('', $2))
  and not exists (
    select 1 from unnest($4::text[]) as word
    where position(lower(word) in lower(p.title || ' ' || coalesce((
      select string_agg(s.text, ' ') from wiki.statement s
      where s.page_id = p.id and s.number = p.version), ''))) = 0
  )
order by lower(p.title), p.id
limit $5;
