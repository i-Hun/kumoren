select scope, memory_time, memory_id from wiki.switch
where scope like 'personal/%' and enabled and not paused
  and exists (select 1 from wiki.switch where scope = 'installation' and enabled)
order by scanned_at nulls first, scope limit 1 for no key update skip locked;
