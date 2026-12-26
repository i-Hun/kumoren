-- Resolve titles and access in the same snapshot. A page can have several
-- excerpts from the run, but only its current automatic citations count.
select s.paused, coalesce(to_char(s.last_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'), '') as last_at,
       s.changes, s.tokens, coalesce(changed.id, '') as page_id, coalesce(changed.title, '') as title
from wiki.switch s
left join lateral (
  select distinct p.id, p.title
  from wiki.evidence e
  join wiki.statement f on f.source = e.source and not f.by_person and f.topic <> ''
  join wiki.page p on p.id = f.page_id and p.version = f.number and p.scope = e.scope
  where e.id = s.last_evidence and e.scope = s.scope and s.changes > 0
    and not p.deleted and p.title <> '' and p.agent = '' and s.enabled
    and exists (select 1 from wiki.switch where scope = 'installation' and enabled)
) changed on true
where s.scope = $1
order by lower(changed.title), changed.id;
