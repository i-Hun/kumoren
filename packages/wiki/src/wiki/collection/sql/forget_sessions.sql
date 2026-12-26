delete from wiki.evidence where session_id <> '' and session_id = any($1::text[])
returning scope, source, id;
