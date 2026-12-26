-- No turn is running under the session lock. An opening waiting for that
-- lock may have begun its transaction before this change. Use the epoch
-- so opened_before cannot skip the new agent even with a turn.opened
-- timestamp from transaction start. Every later turn gets this choice.
insert into skill_hub.chosen_agent (conversation, scope, name, chosen_at)
values ($1, $2, $3, to_timestamp(0))
on conflict (conversation) do update
set scope = excluded.scope, name = excluded.name, chosen_at = excluded.chosen_at;
