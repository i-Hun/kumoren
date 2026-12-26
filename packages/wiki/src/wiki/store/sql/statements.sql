select number, text, source, by_person, topic
from wiki.statement
where page_id = $1
order by number desc, position;
