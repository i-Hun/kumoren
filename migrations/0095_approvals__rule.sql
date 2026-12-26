-- Owner: packages/approvals. Applied migrations are never edited; add a new file.

-- Who may allow the calls of a tool, when an administrator says so (ADR-0113).
-- `tool` is `server/tool`, `server/*` or `send`. Without a row the level of
-- autonomy decides whether anybody is asked, and the person of the turn answers.
create table approvals.rule (
  tool text primary key,
  approvers text[] not null,
  changed_by text not null,
  changed_at timestamptz not null default clock_timestamp(),
  constraint rule_has_approvers
    check (cardinality(approvers) > 0 and array_position(approvers, null) is null)
);
