-- What remains on disk after the hub finishes a delivery.
select message, outcome from triggers.wake where id = $1;
