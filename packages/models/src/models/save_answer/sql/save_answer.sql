-- Saves the answer of one provider call before it is settled.
insert into models.answer (
  request_id,
  input_digest,
  model,
  output,
  input_tokens,
  output_tokens,
  cached_input_tokens,
  cache_write_tokens,
  input_bytes,
  route
)
values ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10);
