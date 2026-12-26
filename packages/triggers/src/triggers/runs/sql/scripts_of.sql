-- The run identifies the request even when two events have the same body.
select r.trigger_id, r.slot, r.message, t.script
from triggers.run r
join triggers.trigger t on t.id = r.trigger_id
where r.session_id = $1 and r.message is not null and t.script is not null;
