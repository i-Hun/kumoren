insert into wiki.statement (page_id, number, position, text, source, by_person)
select $1, $2, position, text, source, by_person
from unnest($3::text[], $4::text[], $5::boolean[])
  with ordinality as given (text, source, by_person, position);
