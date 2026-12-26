-- Owner: packages/sessions. Only the inbox writer knows who sent a message.
alter table sessions.message add column automated boolean not null default false;

-- Older messages have no provenance. Conservatively exclude exact historical
-- run keys, including event slots, goal cycles and their replacement messages.
update sessions.message set automated = true
where request_key ~ '^trigger-[0-9a-f]{32}--?[0-9]+$'
   or request_key ~ '^wake-[0-9a-f]{32}$'
   or request_key ~ '^task-[0-9]+-[0-9a-f]{32}(-[0-9]+){0,2}$';

-- A hub still on the old version cannot attest that a new message is interactive.
alter table sessions.message alter column automated set default true;
