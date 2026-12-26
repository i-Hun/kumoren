-- The next notice of an address, if it wants to hear. The lock of the address
-- lasts until the end of the transaction, so a higher number is never visible
-- before a lower one. An empty team stands for none.
with counted as (
  update webhooks.address
  set last_number = last_number + 1
  where key_id = $1 and url is not null
  returning key_id, last_number
)
insert into webhooks.notice (key_id, number, turn_id, conversation, state, team)
select key_id, last_number, $2, $3, $4, nullif($5, '')
from counted
returning number;
