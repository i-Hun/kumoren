-- Owner: packages/wiki. Applied migrations are never edited; add a new file.

create schema wiki;

-- A page about one project or one person. `scope` is `personal/<person>` or
-- `team/<name>`. `agent` names the written agent whose section of a personal wiki
-- the page is in, empty for the pages of every agent. A deleted page keeps only
-- the digest of its subject, so that no automatic writer makes it again.
create table wiki.page (
  id text primary key,
  scope text not null,
  kind text not null check (kind in ('project', 'person')),
  agent text not null default '',
  subject_digest text not null,
  title text not null check (char_length(title) <= 200),
  version integer not null check (version >= 0),
  deleted boolean not null default false,
  confirmed_at timestamptz not null default clock_timestamp(),
  unique (scope, kind, agent, subject_digest),
  check (kind = 'project' or scope like 'personal/%'),
  check (agent = '' or scope like 'personal/%')
);

-- `author` is the person who wrote the version, empty for an automatic one.
create table wiki.version (
  page_id text not null references wiki.page (id) on delete cascade,
  number integer not null check (number > 0),
  author text not null,
  title text not null,
  written_at timestamptz not null default clock_timestamp(),
  primary key (page_id, number)
);

-- `source` says where the statement is from. `by_person` statements are never
-- replaced by an automatic writer.
create table wiki.statement (
  page_id text not null,
  number integer not null,
  position integer not null,
  text text not null check (char_length(text) between 1 and 2000),
  source text not null check (char_length(source) between 1 and 500),
  by_person boolean not null,
  primary key (page_id, number, position),
  foreign key (page_id, number) references wiki.version on delete cascade
);

-- Sources of statements that a person changed or removed: an automatic writer
-- takes nothing from them into this page again.
create table wiki.withdrawn (
  page_id text not null references wiki.page (id) on delete cascade,
  source text not null,
  primary key (page_id, source)
);

-- Whether the wiki of a person or a team is on. No row says that it is off.
create table wiki.switch (
  scope text primary key,
  enabled boolean not null
);
