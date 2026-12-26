select source from wiki.withdrawn
where page_id = $1 and ($2::text = '' or source = $2);
