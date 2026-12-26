-- Just the slots being moved, in the order they are to be filled.
select m.delivery, coalesce(m.position, m.sequence) as slot,
       t.turn_id is not null as started, m.journal_key is not null as recorded, m.offered
from sessions.message m
left join sessions.turn t on t.session_id = m.session_id and t.message_sequence = m.sequence
where m.session_id = $1 and m.sequence = any($2::bigint[])
order by slot;
