-- A message may choose an agent but cannot change an existing choice.
insert into skill_hub.chosen_agent (conversation, scope, name)
values ($1, $2, $3)
on conflict (conversation) do nothing;
