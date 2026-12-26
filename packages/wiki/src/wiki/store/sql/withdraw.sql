insert into wiki.withdrawn (page_id, source)
select $1, source from unnest($2::text[]) as source
on conflict do nothing;
