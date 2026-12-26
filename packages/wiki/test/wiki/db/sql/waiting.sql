-- Wait for both first writers to reach the primary key held by this transaction.
select pid from pg_stat_get_activity(null)
where pg_backend_pid() = any(pg_blocking_pids(pid));
