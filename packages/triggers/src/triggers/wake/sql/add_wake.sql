-- Repeating the tool call leaves the first request alone, even after it ends.
insert into triggers.wake (id, person_id, session_id, sandbox_name, process, line)
values ($1, $2, $3, $4, $5, $6)
on conflict (id) do nothing;
