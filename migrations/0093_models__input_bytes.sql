-- Owner: packages/models. Applied migrations are never edited; add a new file.

-- The size of the input that `input_tokens` counted, so that the next request
-- can be measured in tokens, and the model the request was routed to: the
-- provider may answer under another name. An answer saved before has 0 and '':
-- unknown.
alter table models.answer
  add column input_bytes bigint not null default 0,
  add column route text not null default '';
