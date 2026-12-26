-- Move the request outside the rolling limit without waiting a day.
update triggers.wake
set created_at = created_at - interval '25 hours'
where id = $1;
