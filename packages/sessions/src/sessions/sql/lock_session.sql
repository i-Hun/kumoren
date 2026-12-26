-- Take the same lock as a turn opening. Look for turns in a separate
-- statement so the snapshot includes any opening that we waited for.
select session_id from sessions.session where session_id = $1 for update;
