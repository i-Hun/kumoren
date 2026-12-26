select p.id, p.scope, p.kind, p.agent, p.title, p.version,
  p.confirmed_at at time zone 'utc' as confirmed_at
from wiki.page p
where p.id = $1 and not p.deleted and p.title <> ''
  and p.scope = any($2::text[])
  and ($4::boolean or p.agent in ('', $3));
