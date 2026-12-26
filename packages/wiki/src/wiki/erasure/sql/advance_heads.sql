-- A form opened before erasure must not be able to submit the erased words
-- as a new manual edit. Only a change to the current version fences the form.
with advanced as (
  update wiki.page set version = version + 1
  where id = any($1::text[]) and title <> ''
  returning id, version, title
), added as (
  insert into wiki.version (page_id, number, author, title)
  select id, version, '', title from advanced
  returning page_id, number
)
insert into wiki.statement (page_id, number, position, text, source, by_person, topic)
select a.page_id, a.number, s.position, s.text, s.source, s.by_person, s.topic
from added a
join wiki.statement s on s.page_id = a.page_id and s.number = a.number - 1;
