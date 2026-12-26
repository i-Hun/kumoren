-- Do not overtake a paid call on a different hub for this person.
with candidate as (
  select e.id from wiki.evidence e join wiki.switch s on s.scope = e.scope
  where e.body <> '' and e.available_at <= now() and s.enabled and not s.paused
    and exists (select 1 from wiki.switch where scope = 'installation' and enabled)
    and not exists (select 1 from wiki.evidence earlier
                    where earlier.scope = e.scope and earlier.body <> '' and earlier.id < e.id)
  order by e.available_at, e.id limit 1 for update of e skip locked
)
update wiki.evidence e set lease = lease + 1, available_at = clock_timestamp() + interval '5 minutes'
from candidate where e.id = candidate.id
returning e.id, e.scope, e.source, e.body, e.lease, e.record_id, e.memory_revision;
