-- Use positions for both the publishing turn and the cut. A writer sees its
-- own progress, later turns only work published by a successful writer.
select active.session_id, coalesce(here.position, here.sequence) as message_position,
       s.through_position, s.body
from sessions.turn active
join sessions.message here on here.session_id = active.session_id and here.sequence = active.message_sequence
left join lateral (
  select coalesce(cut.position, cut.sequence) as through_position, summary.body
  from sessions.summary
  join sessions.message cut on cut.session_id = summary.session_id and cut.sequence = summary.through_sequence
  join sessions.turn writer on writer.turn_id = summary.writer_id
  join sessions.message written on written.session_id = writer.session_id and written.sequence = writer.message_sequence
  where summary.session_id = active.session_id
    and (writer.turn_id = active.turn_id or
         (writer.state = 'done' and coalesce(written.position, written.sequence) < coalesce(here.position, here.sequence)))
  order by through_position desc
  limit 1
) s on true
where active.turn_id = $1;
