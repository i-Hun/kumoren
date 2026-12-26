//// Rules of the models module. Pure: no database, clock, network or process.

import gleam/bit_array
import gleam/crypto
import gleam/int
import gleam/list
import gleam/result
import gleam/string

const per_million = 1_000_000

const id_limit = 128

const id_characters =
  "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.:/"

/// Room for the tokens of the chat template. A token is at least one byte, so
/// the bytes of the input are an upper bound for its tokens.
const template_room = 1024

/// A price that came from the configuration of the hub.
pub opaque type Route {
  Route(
    name: String,
    price_version: String,
    input_price: Int,
    output_price: Int,
    max_output_tokens: Int,
    /// The most tokens of one image, 0 when the model sees none.
    image_tokens: Int,
    /// Input tokens that the provider read from its prompt cache, and those
    /// that it wrote into it. Both are the input price until `caching` says
    /// otherwise.
    cached_input_price: Int,
    cache_write_price: Int,
    /// The route takes `cache_control` marks in a request.
    cache_hints: Bool,
    /// Hub-only binding for replay. Neither value goes into the prompt.
    scope: String,
    prefix_messages: Int,
  )
}

/// What the provider said about its prompt cache: how many of the input tokens
/// it read from there and how many it wrote. Both are 0 when it said nothing.
pub type Cache {
  Cache(read_tokens: Int, write_tokens: Int)
}

pub const no_cache = Cache(read_tokens: 0, write_tokens: 0)

/// The counts that can be priced. A report of more cached tokens than input
/// tokens is broken, and all of the input then has the price of the input.
pub fn cache(
  input_tokens: Int,
  read_tokens read_tokens: Int,
  write_tokens write_tokens: Int,
) -> Cache {
  case
    read_tokens >= 0
    && write_tokens >= 0
    && read_tokens + write_tokens <= input_tokens
  {
    True -> Cache(read_tokens:, write_tokens:)
    False -> no_cache
  }
}

/// Why there is no route.
pub type Invalid {
  /// A configuration value no request can use. The field is named.
  InvalidField(field: String)
}

/// An adapter without a token count passes 0; the answer is then held and the
/// maximum stays counted.
pub type Answer {
  Answer(
    model: String,
    output: String,
    /// All tokens of the input, the cached ones included.
    input_tokens: Int,
    output_tokens: Int,
    cache: Cache,
  )
}

/// How a model call ended without a complete answer. The kind decides whether
/// a second send could buy the same answer twice.
pub type Failure {
  /// No connection was made, so the request did not leave.
  NotConnected
  /// The provider answered with a status other than 200. `wait` is what its
  /// `Retry-After` header asked for.
  Refused(status: Int, wait: Wait)
  /// The answer may have been made and paid for, but was not received or not
  /// read: `timeout`, `connection`, `invalid_reply`, `reply_too_large`.
  Lost(code: String)
  /// The request did not leave and a repeat would not help: `tls`,
  /// `unknown_image`.
  Unusable(code: String)
}

/// What `Retry-After` asked for.
pub type Wait {
  NotAsked
  AskedMs(Int)
  /// The header is there but is neither a whole number of seconds nor absent.
  Unreadable
}

/// A short code of a failure, never the body or a header of the reply of the
/// provider.
pub fn failure_code(failure: Failure) -> String {
  case failure {
    NotConnected -> "connect"
    Refused(status:, ..) -> "http_" <> int.to_string(status)
    Lost(code:) -> code
    Unusable(code:) -> code
  }
}

/// Prices are microdollars per million tokens. There is no default: every value
/// comes from the configuration of the hub.
pub fn route(
  name name: String,
  price_version price_version: String,
  input_price input_price: Int,
  output_price output_price: Int,
  max_output_tokens max_output_tokens: Int,
) -> Result(Route, Invalid) {
  use _ <- result.try(check_identifier(name, "name"))
  use _ <- result.try(check_identifier(price_version, "price_version"))
  use _ <- result.try(check_positive(input_price, "input_price"))
  use _ <- result.try(check_positive(output_price, "output_price"))
  use _ <- result.try(check_positive(max_output_tokens, "max_output_tokens"))
  Ok(Route(
    name: name,
    price_version: price_version,
    input_price: input_price,
    output_price: output_price,
    max_output_tokens: max_output_tokens,
    image_tokens: 0,
    cached_input_price: input_price,
    cache_write_price: input_price,
    cache_hints: False,
    scope: "",
    prefix_messages: 0,
  ))
}

/// The same route with the prices of its prompt cache. `hints` marks the parts
/// of a request that the provider should keep.
pub fn caching(
  route: Route,
  cached_input_price cached_input_price: Int,
  cache_write_price cache_write_price: Int,
  hints hints: Bool,
) -> Result(Route, Invalid) {
  use _ <- result.try(check_positive(cached_input_price, "cached_input_price"))
  use Nil <- result.map(check_positive(cache_write_price, "cache_write_price"))
  Route(..route, cached_input_price:, cache_write_price:, cache_hints: hints)
}

pub fn cacheable(route: Route) -> Bool {
  route.cache_hints || route.cached_input_price < route.input_price
}

pub fn scoped(route: Route, scope: String, prefix_messages: Int) -> Route {
  Route(..route, scope: digest(route.scope <> ":" <> scope), prefix_messages:)
}

pub fn prefix_messages(route: Route) -> Int {
  route.prefix_messages
}

/// Keep legacy request digests for ordinary, unscoped requests.
pub fn request_digest(route: Route, input: String) -> String {
  case route.scope {
    "" -> digest(input)
    _ -> digest(string.inspect(route) <> "\u{0000}" <> input)
  }
}

pub fn cache_hints(route: Route) -> Bool {
  route.cache_hints
}

/// The same route of a model that sees images. The bytes of an image say
/// nothing about its tokens, so their bound comes from the configuration.
pub fn seeing(route: Route, image_tokens: Int) -> Result(Route, Invalid) {
  use Nil <- result.map(check_positive(image_tokens, "image_tokens"))
  Route(..route, image_tokens:)
}

/// The most tokens of one image, 0 when the model sees none.
pub fn image_tokens(route: Route) -> Int {
  route.image_tokens
}

/// What the provider calls the model.
pub fn name(route: Route) -> String {
  route.name
}

/// Kept with every reservation, so an old charge can be explained after a
/// change of prices.
pub fn price_version(route: Route) -> String {
  route.price_version
}

/// Microdollars per million tokens.
pub fn input_price(route: Route) -> Int {
  route.input_price
}

/// Microdollars per million tokens.
pub fn output_price(route: Route) -> Int {
  route.output_price
}

/// The most that a request on this route may ask for.
pub fn max_output_tokens(route: Route) -> Int {
  route.max_output_tokens
}

/// Rounds up once at the end, so a paid request never costs zero.
pub fn cost_micro(
  route: Route,
  input_tokens: Int,
  output_tokens: Int,
  cache: Cache,
) -> Int {
  let plain = input_tokens - cache.read_tokens - cache.write_tokens
  round_up(
    plain
    * route.input_price
    + cache.read_tokens
    * route.cached_input_price
    + cache.write_tokens
    * route.cache_write_price
    + output_tokens
    * route.output_price,
  )
}

fn round_up(exact: Int) -> Int {
  { exact + per_million - 1 } / per_million
}

pub fn maximum_input(route: Route, input: String, images: Int) -> Int {
  bit_array.byte_size(bit_array.from_string(input))
  + images
  * route.image_tokens
  + template_room
}

/// The most this request can cost. Every byte of the input is a token bound,
/// `images` of them come on top, and the rest is room for the tokens of the chat
/// template. The label that an image travels with is shorter than its name in
/// the input. No cache hit is assumed: every input token has the highest of the
/// three input prices.
pub fn maximum_micro(route: Route, input: String, images images: Int) -> Int {
  let tokens = maximum_input(route, input, images)
  let dearest =
    int.max(
      route.input_price,
      int.max(route.cached_input_price, route.cache_write_price),
    )
  round_up(tokens * dearest + route.max_output_tokens * route.output_price)
}

/// The most that a request without any input can cost. No request reserves less,
/// so a lower limit refuses all of them.
pub fn smallest_request_micro(route: Route) -> Int {
  maximum_micro(route, "", images: 0)
}

/// Identifies the input in the reservation: the text itself is not stored and
/// a repeat with another input is refused.
pub fn digest(input: String) -> String {
  crypto.hash(crypto.Sha256, bit_array.from_string(input))
  |> bit_array.base16_encode
  |> string.lowercase
}

/// An identifier is 1..128 characters from `A-Za-z0-9-_.:/`.
fn check_identifier(value: String, field: String) -> Result(Nil, Invalid) {
  case is_identifier(value) {
    True -> Ok(Nil)
    False -> Error(InvalidField(field: field))
  }
}

fn is_identifier(value: String) -> Bool {
  let characters = string.to_graphemes(value)
  let length = list.length(characters)
  length > 0
  && length <= id_limit
  && list.all(characters, string.contains(id_characters, _))
}

fn check_positive(value: Int, field: String) -> Result(Nil, Invalid) {
  case value < 1 {
    True -> Error(InvalidField(field: field))
    False -> Ok(Nil)
  }
}
