-- Everything that this person set to start, with its history.
with runs as (
  delete from triggers.run r using triggers.trigger t
  where r.trigger_id = t.id and t.person_id = $1
), wakes as (
  delete from triggers.wake where person_id = $1
)
delete from triggers.trigger where person_id = $1;
