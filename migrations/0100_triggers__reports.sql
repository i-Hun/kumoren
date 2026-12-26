-- Owner: packages/triggers. Applied migrations are never edited; add a new file.

-- The result of a run may also go to the chat of the person: not at all, always,
-- or only when the agent has something to report.
alter table triggers.trigger
  add column report text not null default 'kept'
    check (report in ('kept', 'chat', 'chat_if_news'));

-- What became of that message; none for a run whose result stays in its
-- conversation.
alter table triggers.run
  add column delivery text
    check (delivery in ('waiting', 'delivered', 'quiet', 'failed')),
  add column delivery_note text,
  -- The first send that did not work.
  add column failing_since timestamptz;
