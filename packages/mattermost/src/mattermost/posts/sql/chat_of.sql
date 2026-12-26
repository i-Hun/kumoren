-- The linked account of a person and the direct channel that it wrote in last.
-- A thread `<channel>:<thread>` counts as its channel.
select
  a.mattermost_user_id,
  split_part(p.channel_id, ':', 1) as channel_id
from mattermost.account a
join mattermost.post p on p.mattermost_user_id = a.mattermost_user_id
where a.person_id = $1
order by p.created_at desc
limit 1;
