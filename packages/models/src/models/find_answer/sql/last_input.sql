-- The newest measured input among the answers of one model under these ids.
select input_tokens, input_bytes
from models.answer
where request_id = any($1) and route = $2 and input_bytes > 0
order by created_at desc
limit 1;
