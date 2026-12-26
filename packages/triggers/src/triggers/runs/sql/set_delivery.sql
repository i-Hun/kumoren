-- What became of the message to the chat. An empty note stands for none.
update triggers.run
set delivery = $3, delivery_note = nullif($4, '')
where trigger_id = $1 and slot = $2;
