-- Owner: packages/sessions. The sequence stays the identity on every receipt.
alter table sessions.message
  drop constraint message_delivery_check,
  add constraint message_delivery_check check (delivery in ('next', 'current', 'cancelled')),
  add column position bigint,
  add column offered boolean not null default false;
