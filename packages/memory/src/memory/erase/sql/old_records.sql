-- Records that nobody has changed for this many days.
select record_id
from memory.record
where updated_at < clock_timestamp() - $1::int * interval '1 day'
order by record_id
limit $2 for update skip locked;
