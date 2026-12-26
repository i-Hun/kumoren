-- The saved answer of one request id, if it was saved.
select
  input_digest,
  model,
  output,
  input_tokens,
  output_tokens,
  cached_input_tokens,
  cache_write_tokens,
  input_bytes,
  route
from models.answer
where request_id = $1;
