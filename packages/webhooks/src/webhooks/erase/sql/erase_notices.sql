-- Every notice of one address.
delete from webhooks.notice where key_id = $1;
