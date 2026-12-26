insert into approvals.rule (tool, approvers, changed_by)
values ($1, $2, $3)
on conflict (tool) do update
set approvers = excluded.approvers,
  changed_by = excluded.changed_by,
  changed_at = clock_timestamp();
