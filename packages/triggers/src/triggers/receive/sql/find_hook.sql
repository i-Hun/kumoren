-- A trigger that waits for events, with how many of its runs wait.
select
  t.check_kind,
  coalesce(t.check_header, '') as check_header,
  t.salt,
  coalesce(t.only_field, '') as only_field,
  coalesce(t.only_values, '{}') as only_values,
  t.paused,
  (
    select count(*) from triggers.run r
    where r.trigger_id = t.id and r.state = 'due'
  ) as waiting
from triggers.trigger t
where t.id = $1 and t.removed_at is null and t.check_kind is not null;
