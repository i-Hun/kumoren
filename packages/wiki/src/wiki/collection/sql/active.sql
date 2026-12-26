select e.id from wiki.evidence e join wiki.switch s on e.scope = s.scope
join wiki.switch i on i.scope = 'installation'
where e.id = $1 and e.lease = $2 and e.body <> '' and e.available_at > clock_timestamp()
  and s.enabled and not s.paused and i.enabled
for share of i, s for update of e;
