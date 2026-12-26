select number, text, source, by_person
from wiki.statement
where page_id = $1
order by number desc, position;
