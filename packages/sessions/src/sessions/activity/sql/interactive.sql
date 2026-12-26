-- Require an opening and check every correction, including unread ones.
select exists (
  select 1 from sessions.turn t
  join sessions.message m on m.session_id = t.session_id and m.sequence = t.message_sequence
  where t.turn_id = $1 and not m.automated
    and not exists (
      select 1 from sessions.message c where c.target_turn_id = t.turn_id and c.automated
    )
) as interactive;
