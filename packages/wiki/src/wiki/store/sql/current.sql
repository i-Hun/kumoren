select s.text, s.source, s.by_person, s.topic
from wiki.statement s
join wiki.page p on p.id = s.page_id and p.version = s.number
where p.id = $1
order by s.position;
