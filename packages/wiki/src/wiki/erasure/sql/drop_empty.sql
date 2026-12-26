-- Retain only the subject digest and version counter of a wholly erased page.
-- It may be filled again, but never with the number of a stale open form.
with hidden as (
  update wiki.page p set title = ''
  where p.id = any($1::text[]) and not p.deleted
    and not exists (select 1 from wiki.statement s where s.page_id = p.id)
    and not exists (
      select 1 from wiki.version v where v.page_id = p.id and v.author <> ''
    )
  returning id
)
delete from wiki.version v
using wiki.page p
where p.id = any($1::text[]) and v.page_id = p.id and v.author = ''
  and (v.number < p.version or p.id in (select id from hidden))
  and not exists (
    select 1 from wiki.statement s where s.page_id = p.id and s.number = v.number
  );
