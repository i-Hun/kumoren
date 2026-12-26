-- These conversations' wakes, run messages and the events behind them.
with wakes as (
  delete from triggers.wake where session_id = any($1::text[])
)
update triggers.run
set event = null, message = null
where session_id = any($1::text[]);
