-- Owner: packages/wiki. Applied migrations are never edited; add a new file.

alter table wiki.statement add column topic text not null default '';
create index statement_source on wiki.statement (source, page_id);

-- The personal switch is also the serialization point for a memory scan.
alter table wiki.switch
  add column paused boolean not null default false,
  add column scanned_at timestamptz,
  add column memory_time text not null default '',
  add column memory_id text not null default '',
  add column last_at timestamptz,
  add column changes integer not null default 0,
  add column tokens bigint not null default 0;

-- Each accepted message and each memory revision is scheduled in the same
-- transaction as its receipt or cursor. Only pending, screened inputs have text.
create table wiki.evidence (
  id bigint generated always as identity primary key,
  scope text not null references wiki.switch(scope) on delete cascade,
  session_id text not null default '',
  sequence bigint not null default 0,
  record_id text not null default '',
  source text not null,
  body text not null,
  lease bigint not null default 0,
  available_at timestamptz not null default clock_timestamp(),
  check (scope like 'personal/%'),
  check ((session_id <> '' and sequence > 0 and record_id = '') or
         (session_id = '' and sequence = 0 and record_id <> '')),
  unique (scope, session_id, sequence, record_id)
);
create index evidence_session on wiki.evidence (session_id) where session_id <> '';
create index evidence_memory on wiki.evidence (record_id) where record_id <> '';
create index evidence_pending on wiki.evidence (scope, id) where body <> '';
