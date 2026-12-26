-- Even an answer arriving during a pause is useful on resume. A deletion,
-- however, must also fence the saving of the paid model's replay data.
select id from wiki.evidence where id = $1 for update;
