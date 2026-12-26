-- Count the attempt even if the launcher or the permission check fails.
update triggers.wake set checked_at = clock_timestamp()
where id = $1 and ended_at is null;
