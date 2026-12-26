-- An edited statement in a personal wiki now has the person's own words.
-- Keep those words, but not the citation. An empty $3 erases the person too.
with withdrawals as (
  delete from wiki.withdrawn
  where page_id = any($1::text[]) and source = any($2::text[])
), corrected as (
  update wiki.statement set source = $3
  where page_id = any($1::text[]) and source = any($2::text[])
    and by_person and $3::text <> ''
  returning page_id, number
), gone as (
  delete from wiki.statement
  where page_id = any($1::text[]) and source = any($2::text[])
    and (not by_person or $3 = '')
  returning page_id, number
), changed as (
  select page_id, number from corrected
  union all
  select page_id, number from gone
)
select distinct c.page_id
from changed c
join wiki.page p on p.id = c.page_id and p.version = c.number;
