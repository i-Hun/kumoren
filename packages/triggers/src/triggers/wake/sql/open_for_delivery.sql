-- Stop or erasure may have intervened while the hub checked permission.
select id from triggers.wake where id = $1 and ended_at is null;
