update wiki.evidence set available_at = clock_timestamp(), lease = lease + 1
where id = $1 and lease = $2 and body <> '';
