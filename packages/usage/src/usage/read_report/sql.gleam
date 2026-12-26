//// This module contains the code to run the sql queries defined in
//// `./src/usage/read_report/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import pog

/// A row you get from running the `report_spend` query
/// defined in `./src/usage/read_report/sql/report_spend.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type ReportSpendRow {
  ReportSpendRow(
    key: String,
    requests: Int,
    settled_micro: Int,
    unsettled_micro: Int,
    input_tokens: Int,
    output_tokens: Int,
  )
}

/// The sent and settled requests of the period $1, under one key each. $2 is
/// empty for all accounts, otherwise only what counts for that account. $3 says
/// what the key is: the day or the month in UTC, the model, the turn, or else the
/// share of the request that is like $4, empty when it has none. $5 is empty for
/// the whole history, otherwise the first day in UTC that counts. Settled and
/// unsettled money stay apart; the tokens are those of the settled requests.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn report_spend(
  db: pog.Connection,
  r_period: String,
  s_account: String,
  arg_3: String,
  arg_4: String,
  arg_5: String,
) -> Result(pog.Returned(ReportSpendRow), pog.QueryError) {
  let decoder = {
    use key <- decode.field(0, decode.string)
    use requests <- decode.field(1, decode.int)
    use settled_micro <- decode.field(2, decode.int)
    use unsettled_micro <- decode.field(3, decode.int)
    use input_tokens <- decode.field(4, decode.int)
    use output_tokens <- decode.field(5, decode.int)
    decode.success(ReportSpendRow(
      key:,
      requests:,
      settled_micro:,
      unsettled_micro:,
      input_tokens:,
      output_tokens:,
    ))
  }

  "-- The sent and settled requests of the period $1, under one key each. $2 is
-- empty for all accounts, otherwise only what counts for that account. $3 says
-- what the key is: the day or the month in UTC, the model, the turn, or else the
-- share of the request that is like $4, empty when it has none. $5 is empty for
-- the whole history, otherwise the first day in UTC that counts. Settled and
-- unsettled money stay apart; the tokens are those of the settled requests.
select
  case $3::text
    when 'day' then to_char(r.created_at at time zone 'UTC', 'YYYY-MM-DD')
    when 'month' then to_char(r.created_at at time zone 'UTC', 'YYYY-MM')
    when 'model' then coalesce(c.model_actual, r.route)
    when 'turn' then r.turn_id
    else coalesce(g.account, '')
  end as key,
  count(*) as requests,
  coalesce(sum(coalesce(c.cost_micro, r.maximum_micro))
    filter (where r.state = 'settled'), 0)::bigint as settled_micro,
  coalesce(sum(r.maximum_micro)
    filter (where r.state = 'sent'), 0)::bigint as unsettled_micro,
  coalesce(sum(c.input_tokens)
    filter (where r.state = 'settled'), 0)::bigint as input_tokens,
  coalesce(sum(c.output_tokens)
    filter (where r.state = 'settled'), 0)::bigint as output_tokens
from usage.reservation r
left join usage.charge c on c.request_id = r.request_id
left join usage.share g on g.request_id = r.request_id and g.account like $4
where r.period = $1 and r.state in ('sent', 'settled')
  and ($5::text = ''
    or r.created_at >= ($5::text::date)::timestamp at time zone 'UTC')
  and ($2::text = '' or exists (
    select 1 from usage.share s
    where s.request_id = r.request_id and s.account = $2
  ))
group by 1
order by 1;
"
  |> pog.query
  |> pog.parameter(pog.text(r_period))
  |> pog.parameter(pog.text(s_account))
  |> pog.parameter(pog.text(arg_3))
  |> pog.parameter(pog.text(arg_4))
  |> pog.parameter(pog.text(arg_5))
  |> pog.returning(decoder)
  |> pog.execute(db)
}
