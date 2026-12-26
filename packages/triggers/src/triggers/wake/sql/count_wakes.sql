-- An ended wake still counts against the conversation's rolling day.
select
  exists(select 1 from triggers.wake where id = $1) as repeated,
  (select count(*) from triggers.wake
   where person_id = $2 and ended_at is null) as open_for_person,
  (select count(*) from triggers.wake
   where session_id = $3 and created_at >= now() - interval '24 hours') as recent_for_session;
