update wiki.switch set scanned_at = clock_timestamp(), memory_time = $2, memory_id = $3
where scope = $1;
