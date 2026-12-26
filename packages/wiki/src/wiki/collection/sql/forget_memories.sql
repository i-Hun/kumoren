delete from wiki.evidence where record_id <> '' and record_id = any($1::text[])
returning scope, source, id;
