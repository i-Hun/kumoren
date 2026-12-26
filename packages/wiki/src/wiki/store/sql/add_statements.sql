insert into wiki.statement (page_id, number, position, text, source, by_person, topic)
select $1, $2, position, text, source, by_person, topic
from unnest($3::text[], $4::text[], $5::boolean[], $6::text[])
  with ordinality as given (text, source, by_person, topic, position);
