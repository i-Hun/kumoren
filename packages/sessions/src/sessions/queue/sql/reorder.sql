-- Match each sequence in the requested order to the corresponding old slot.
update sessions.message m set position = moved.slot
from unnest($2::bigint[], $3::bigint[]) as moved(sequence, slot)
where m.session_id = $1 and m.sequence = moved.sequence
  and coalesce(m.position, m.sequence) <> moved.slot;
