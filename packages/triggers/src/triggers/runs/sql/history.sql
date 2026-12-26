-- The newest runs of a trigger of this person. An empty text stands for none.
select
  extract(epoch from r.planned_at)::bigint as planned_at,
  r.state,
  coalesce(r.note, '') as note,
  coalesce(r.conversation, '') as conversation,
  coalesce(r.delivery, '') as delivery,
  coalesce(r.delivery_note, '') as delivery_note
from triggers.run r
join triggers.trigger t on t.id = r.trigger_id
where t.id = $1 and t.person_id = $2
order by r.planned_at desc
limit 100;
