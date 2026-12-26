select id, scope, kind, agent, title, version, deleted
from wiki.page
where id = $1
for update;
