-- A concurrent insert may have committed after claim_page took its snapshot.
-- Lock by subject, never by the shorter page id alone.
select id, title, version, deleted
from wiki.page
where scope = $1 and kind = $2 and agent = $3 and subject_digest = $4
for update;
