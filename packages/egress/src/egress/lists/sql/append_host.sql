-- Concurrent additions see the current row. A missing list stays inherited.
update egress.list
set hosts = case when $2::text = any(hosts) then hosts
                 else array_append(hosts, $2) end,
    changed_at = clock_timestamp()
where scope = $1
returning hosts;
