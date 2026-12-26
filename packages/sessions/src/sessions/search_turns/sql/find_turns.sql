-- One excerpt per finished turn. Prefer the question when both match.
-- Personal answers wrap the visible text in JSON; imports can be plain text.
-- strpos treats even %, _ and backslash literally.
select t.session_id, t.turn_id, hit.question,
       substr(hit.body, greatest(1, hit.pos - 60), 320) as snippet
from sessions.turn t
join sessions.session s on s.session_id = t.session_id
join sessions.message m on m.session_id = t.session_id and m.sequence = t.message_sequence
left join sessions.answer a on a.turn_id = t.turn_id and t.state = 'done'
cross join lateral (
  select part.question, part.body, strpos(lower(part.body), lower($2::text)) as pos
  from (values
    (true, m.body),
    (false, case
      when not pg_input_is_valid(a.body, 'jsonb') then a.body
      when jsonb_typeof(a.body::jsonb -> 'text') is distinct from 'string' then a.body
      when a.body::jsonb - 'text' = '{}'::jsonb then a.body::jsonb ->> 'text'
      else a.body end)
  ) part(question, body)
  where strpos(lower(part.body), lower($2::text)) > 0
  order by part.question desc
  limit 1
) hit
where t.session_id = any($1::text[]) and t.finished_at is not null
  and s.last_sequence > s.removed_through
  and not m.automated
order by m.created_at desc, t.session_id desc, m.sequence desc
limit 20;
