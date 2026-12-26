-- Owner: packages/triggers. Applied migrations are never edited; add a new file.

-- A background command can wake its conversation once, even after a restart.
create table triggers.wake (
  id text primary key,
  person_id text not null,
  session_id text not null,
  sandbox_name text not null,
  process integer not null check (process > 0),
  line text not null,
  created_at timestamptz not null default now(),
  checked_at timestamptz,
  -- Keep the first message until the conversation has taken it.
  message text,
  ended_at timestamptz,
  outcome text
);

create index wake_open on triggers.wake (checked_at nulls first, created_at, id)
  where ended_at is null;
create index wake_of_person on triggers.wake (person_id, ended_at);
create index wake_of_session on triggers.wake (session_id, created_at);
