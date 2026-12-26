-- What the delivery of a run needs from its trigger. An empty team stands for
-- none.
select name, report, coalesce(team, '') as team
from triggers.trigger
where id = $1;
