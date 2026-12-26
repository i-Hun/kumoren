-- A test puts a request into an earlier day: the turn comes first.
insert into usage.turn (turn_id) values ($1);
