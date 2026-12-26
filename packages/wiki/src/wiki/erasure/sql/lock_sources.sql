-- Lock before taking the snapshot that removes evidence: a save that held
-- the page while we waited may have copied a quote into another version.
select p.id
from wiki.page p
where ($1::text = '' or p.scope = $1)
  and (
    exists (select 1 from wiki.statement s
            where s.page_id = p.id and s.source = any($2::text[]))
    or exists (select 1 from wiki.withdrawn w
               where w.page_id = p.id and w.source = any($2::text[]))
  )
order by p.id
for update;
