-- Runs that wait to be sent, the longest unseen first, with what they need.
with found as (
  select r.trigger_id, r.slot
  from triggers.run r
  where r.state = 'due'
  order by r.looked_at nulls first, r.planned_at
  limit 100
  for update skip locked
),
looked as (
  update triggers.run r
  set looked_at = now()
  from found
  where r.trigger_id = found.trigger_id and r.slot = found.slot
  returning r.trigger_id, r.slot, r.planned_at, r.event
)
select
  l.trigger_id,
  l.slot,
  extract(epoch from l.planned_at)::bigint as planned_at,
  extract(epoch from now() - l.planned_at)::bigint as late_seconds,
  to_char(
    l.planned_at at time zone coalesce(t.zone, 'UTC'), 'YYYY-MM-DD HH24:MI'
  ) as planned_wall,
  coalesce(t.zone, 'UTC') as zone,
  t.person_id,
  coalesce(t.team, '') as team,
  t.name,
  t.prompt,
  coalesce(t.conversation, '') as conversation,
  coalesce(l.event, '') as event,
  coalesce(t.script, '') as script,
  t.report
from looked l
join triggers.trigger t on t.id = l.trigger_id;
