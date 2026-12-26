-- Like a read, a conversation without a message is unknown. A waiting
-- or stopping turn still has state 'running'.
select exists (
  select 1 from sessions.turn where session_id = $1 and state = 'running'
) as running
where exists (select 1 from sessions.message where session_id = $1);
