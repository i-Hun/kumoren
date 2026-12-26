-- Owner: packages/triggers. Applied migrations are never edited; add a new file.

-- A trigger of events may start a run for some events only: those whose JSON
-- body has one of these values in this field.
alter table triggers.trigger
  add column only_field text,
  add column only_values text[],
  add constraint trigger_only check (
    num_nonnulls(only_field, only_values) in (0, 2)
    and (only_field is null or check_kind is not null)
  );
