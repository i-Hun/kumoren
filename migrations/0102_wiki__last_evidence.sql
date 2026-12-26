-- Owner: packages/wiki. Applied migrations are never edited; add a new file.

-- A high-water mark, not a copy of a source or page. Removing evidence must
-- leave the last run empty rather than falling back to an earlier run.
alter table wiki.switch add column last_evidence bigint;
alter table wiki.evidence add column memory_revision text not null default '';
