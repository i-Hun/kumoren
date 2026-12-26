with finished as (
  update wiki.evidence set body = '' where id = $1 and lease = $2 returning scope
)
update wiki.switch set last_at = clock_timestamp(), last_evidence = $1, changes = $3, tokens = $4
where scope in (select scope from finished);
