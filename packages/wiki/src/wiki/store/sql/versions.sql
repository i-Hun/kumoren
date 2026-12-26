select number, author, title, written_at at time zone 'utc' as written_at
from wiki.version
where page_id = $1
order by number desc;
