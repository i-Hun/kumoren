update wiki.page set confirmed_at = clock_timestamp() where id = $1;
