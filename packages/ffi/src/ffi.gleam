//// Bridges to packages without types. No logic of ours lives here.
////
//// HTTP through `httpc`, gRPC through `grpcbox`, jobs and cron through `Oban`.

import ffi/address
import ffi/aes
import ffi/application
import ffi/clock
import ffi/cron
import ffi/database
import ffi/directory
import ffi/download
import ffi/ed25519
import ffi/grpc
import ffi/grpc_server
import ffi/http_messages
import ffi/inflate
import ffi/kept
import ffi/memory
import ffi/oidc
import ffi/queue
import ffi/rsa
import ffi/signal
import ffi/stdio
import gleam/erlang/atom
import gleam/erlang/charlist
import gleam/erlang/process
import gleam/result
import gleam/string

pub type DirectoryFailure {
  DirectoryUnreadable(reason: String)
  NonUtf8Filename
}

/// All entries, or an error if even one name cannot be represented.
pub fn directory_names(path: String) -> Result(List(String), DirectoryFailure) {
  use why <- result.map_error(directory.names(path))
  case why {
    directory.Unreadable(reason) -> DirectoryUnreadable(atom.to_string(reason))
    directory.NotUtf8 -> NonUtf8Filename
  }
}

/// Runs a function when the VM is asked to stop. The VM waits until it returns.
pub const on_sigterm = signal.on_sigterm

/// Why the signal is not trapped.
pub type SignalFailure =
  signal.Failure

/// The reason as Elixir gave it.
pub const signal_failure_to_string = signal.failure_to_string

/// Ends the whole VM at once, with this exit code.
pub const halt = signal.halt

/// Why there is no public key or signature: the private key is not 32 bytes
/// long.
pub type SigningFailure =
  ed25519.Failure

/// The public key of a private one, which is any 32 bytes.
pub const ed25519_public_key = ed25519.public_key

/// Takes the message and the private key. The signature has 64 bytes.
pub const ed25519_sign = ed25519.sign

/// Takes the message, the signature and the public key. A key of another length
/// than 32 bytes verifies nothing.
pub const ed25519_verify = ed25519.verify

/// Takes the message, the signature, and the modulus and exponent of an RSA key
/// as big-endian bytes. Whether the signature is `RS256` of the message.
pub const rsa_verify_sha256 = rsa.verify_sha256

/// Why `kept` has no text.
pub type NotKept =
  kept.NotKept

/// Keeps a text in memory under a name, for all processes, until a time in
/// milliseconds.
pub const keep = kept.keep

/// The text kept under a name and until when, unless that is over.
pub const kept = kept.kept

/// Sign-in at an OpenID Connect provider through `oidcc`.
pub const oidc_start = oidc.start

/// Why nothing keeps the settings of the provider. A provider that does not
/// answer is no such failure: `oidc_start` tries again until it does.
pub type OidcStartFailure =
  oidc.StartFailure

/// The reason as Erlang wrote it, for the log.
pub const oidc_start_failure_to_string = oidc.start_failure_to_string

/// One client of the provider that `oidc_start` got under this `name`. The last
/// three arguments make the caller's own errors: the provider said no, its
/// answer did not pass a check, or it gave no clear answer.
pub const oidc_client = oidc.client

/// Where the person signs in. Takes the scopes, the `state` that comes back,
/// the `nonce` that the token must hold and the verifier for PKCE.
pub const oidc_sign_in_url = oidc.sign_in_url

/// Reads the scopes that the provider says it knows. Takes its name.
pub const oidc_scopes_supported = oidc.scopes_supported

/// Exchanges the code of a finished sign-in. Takes the nonce and the verifier
/// of `oidc_sign_in_url`.
pub const oidc_exchange = oidc.exchange

/// Asks the provider whether it still knows this person. Takes the refresh
/// token and the subject that it must belong to.
pub const oidc_refresh = oidc.refresh

/// Why bytes were not sealed or not opened.
pub type SealFailure =
  aes.Failure

/// Encrypts with AES-256-GCM. Takes the bytes, a key of 32 bytes and what they
/// are about, which is bound to them but not kept. Equal bytes give another
/// result each time.
pub const aes_seal = aes.seal

/// The bytes that `aes_seal` got. Fails with another key, about another thing,
/// or when somebody changed the sealed bytes.
pub const aes_open = aes.open

/// Convert only lost sockets that pog 4.1 cannot represent as a QueryError.
pub const connected = database.connected

/// Whether a connection of `pog` belongs to an open transaction.
pub const joined = database.joined

/// One connection of a pool of `pog` for work that may take long.
pub const held = database.held

/// The connections to one gRPC server.
pub type Channel =
  grpc.Channel

/// Why no channel was opened. A server that does not answer is no such failure:
/// the first call finds it out.
pub type GrpcOpenFailure =
  grpc.OpenFailure

/// The reason alone, without the name of the channel.
pub const grpc_open_failure_to_string = grpc.open_failure_to_string

/// PEM files. Both sides prove who they are.
pub type Certificates {
  Certificates(authority: String, certificate: String, key: String)
}

/// Why a gRPC call has no result. After `Timeout` or `Unreachable` the server
/// may still have done the work.
pub type Failure {
  /// The server answered with a status other than OK.
  Refused(status: Int, message: String)
  Timeout
  /// No connection, or it was lost before the server said how the call ended.
  Unreachable(detail: String)
}

/// Names a server for `call_grpc`. It does not wait for the server.
pub fn open_grpc(
  name name: String,
  host host: String,
  port port: Int,
  certificates certificates: Certificates,
) -> Result(Channel, GrpcOpenFailure) {
  grpc.open(
    name,
    host,
    port,
    certificates.authority,
    certificates.certificate,
    certificates.key,
  )
}

/// Why the server does not listen.
pub type GrpcServeFailure =
  grpc_server.StartFailure

/// The reason alone, without the address.
pub const grpc_serve_failure_to_string = grpc_server.start_failure_to_string

/// Answers unary gRPC calls over mutual TLS.
pub const serve_grpc = grpc_server.start

/// Sends one message and folds over the answers. `Ok` is the word of the server.
pub fn call_grpc(
  channel: Channel,
  path path: String,
  message message: BitArray,
  timeout_ms timeout_ms: Int,
  from state: state,
  with fold: fn(state, BitArray) -> state,
) -> Result(state, Failure) {
  // grpcbox writes to the mailbox of the caller, also after a timeout, so
  // each call gets a process of its own.
  let reply = process.new_subject()
  let caller =
    process.spawn_unlinked(fn() {
      let selector = process.new_selector() |> process.select_other(grpc.event)
      let answer = case grpc.start(channel, path, message, timeout_ms) {
        Ok(_) ->
          grpc.collect(selector, monotonic_ms() + timeout_ms, state, fold)
          |> result.map_error(grpc_failure)
        Error(reason) -> Error(Unreachable(string.inspect(reason)))
      }
      process.send(reply, answer)
    })
  let monitor = process.monitor(caller)
  let answer =
    process.new_selector()
    |> process.select(reply)
    |> process.select_specific_monitor(monitor, fn(down) {
      Error(Unreachable(string.inspect(down)))
    })
    |> process.selector_receive(timeout_ms)
  process.demonitor_process(monitor)
  case answer {
    Ok(answer) -> answer
    Error(Nil) -> {
      process.kill(caller)
      Error(Timeout)
    }
  }
}

fn grpc_failure(end: grpc.End) -> Failure {
  case end {
    grpc.Expired -> Timeout
    grpc.Failed(status, message) -> Refused(status:, message:)
    grpc.NoStatus -> Unreachable("the stream ended without a status")
  }
}

/// Why there is no reply. After `HttpTimeout` or `HttpBroken` the server may
/// still have done the work.
pub type HttpFailure {
  HttpTimeout
  /// The certificate or the handshake was refused.
  HttpTls
  /// No connection.
  HttpUnreachable
  /// The connection broke or the reply was not HTTP.
  HttpBroken
}

/// Milliseconds of a clock that never goes back. Only the difference of two
/// readings means anything.
pub const monotonic_ms = clock.monotonic_ms

/// Sets the receive buffer in bytes for connections accepted from now on.
pub const set_receive_buffer = application.set_receive_buffer

/// Shares a value between processes without copying it. It stays until VM exit.
pub const share = memory.share

/// Reclaims garbage of the calling process before it goes idle.
pub const collect_garbage = memory.collect_garbage

/// Why the memory of a process could not be read.
pub type MemoryFailure =
  memory.Failure

/// Bytes held by a running process, excluding large binaries.
pub const memory_of = memory.memory_of

/// Status, headers with lower-case names, and body. Any status is a reply, not
/// a failure.
pub type HttpReply =
  http_messages.Reply

/// One POST request with `httpc`, the client of Erlang. `gleam_httpc` wraps it
/// too, but cannot switch off its repeat after a `Retry-After` reply. The request
/// is sent once, follows no redirect and trusts the authorities of the system.
pub fn http_post(
  url url: String,
  headers headers: List(#(String, String)),
  content_type content_type: String,
  body body: BitArray,
  timeout_ms timeout_ms: Int,
) -> Result(HttpReply, HttpFailure) {
  let text = charlist.from_string
  #(text(url), http_messages.request_headers(headers), text(content_type), body)
  |> http_send("post", _, timeout_ms)
}

/// The methods of `http_request`. PUT and PATCH carry the supplied body.
pub type HttpMethod {
  HttpGet
  HttpPut(content_type: String, body: BitArray)
  HttpPatch(content_type: String, body: BitArray)
  HttpDelete
}

/// Like `http_post`, with the other methods.
pub fn http_request(
  method method: HttpMethod,
  url url: String,
  headers headers: List(#(String, String)),
  timeout_ms timeout_ms: Int,
) -> Result(HttpReply, HttpFailure) {
  let text = charlist.from_string
  let ask = #(text(url), http_messages.request_headers(headers))
  let with = fn(kind, body) { #(ask.0, ask.1, text(kind), body) }
  case method {
    HttpGet -> http_send("get", ask, timeout_ms)
    HttpDelete -> http_send("delete", ask, timeout_ms)
    HttpPut(kind, body) -> http_send("put", with(kind, body), timeout_ms)
    HttpPatch(kind, body) -> http_send("patch", with(kind, body), timeout_ms)
  }
}

fn http_send(
  method: String,
  request: request,
  timeout_ms: Int,
) -> Result(HttpReply, HttpFailure) {
  use _ <- result.try(http_messages.start() |> result.replace_error(HttpBroken))
  http_messages.httpc_request(
    atom.create(method),
    request,
    http_messages.request_options(timeout_ms),
    http_messages.client_options([]),
  )
  |> http_messages.reply
  |> result.map_error(http_failure)
}

/// A whole reply, or what the fold made of the body of one with status 200.
pub type HttpAnswer(state) {
  HttpWhole(HttpReply)
  HttpStreamed(state)
}

/// Like `http_post`, but the body of a reply with status 200 is folded while it
/// arrives: `fold` gets the headers and the next bytes, cut anywhere. Bytes that
/// came together with the headers may wait for the next ones. The end of a body
/// without a length looks the same whether the server finished or broke off, so
/// the caller must know from the bytes that they are complete. `fold` runs in a
/// process of its own and is killed with it soon after the timeout.
pub fn http_post_stream(
  url url: String,
  headers headers: List(#(String, String)),
  content_type content_type: String,
  body body: BitArray,
  timeout_ms timeout_ms: Int,
  from state: state,
  with fold: fn(state, List(#(String, String)), BitArray) -> state,
) -> Result(HttpAnswer(state), HttpFailure) {
  let text = charlist.from_string
  let request = #(
    text(url),
    http_messages.request_headers(headers),
    text(content_type),
    body,
  )
  http_stream("post", request, timeout_ms, state, fold)
}

/// Like `http_post_stream`, with a GET request.
pub fn http_get_stream(
  url url: String,
  headers headers: List(#(String, String)),
  timeout_ms timeout_ms: Int,
  from state: state,
  with fold: fn(state, List(#(String, String)), BitArray) -> state,
) -> Result(HttpAnswer(state), HttpFailure) {
  let text = charlist.from_string
  let request = #(text(url), http_messages.request_headers(headers))
  http_stream("get", request, timeout_ms, state, fold)
}

fn http_stream(
  method: String,
  request: request,
  timeout_ms: Int,
  state: state,
  fold: fn(state, List(#(String, String)), BitArray) -> state,
) -> Result(HttpAnswer(state), HttpFailure) {
  use _ <- result.try(http_messages.start() |> result.replace_error(HttpBroken))
  let method = atom.create(method)
  case http_messages.stream(method, request, timeout_ms, state, fold) {
    Ok(http_messages.Unfolded(reply)) -> Ok(HttpWhole(reply))
    Ok(http_messages.Folded(state)) -> Ok(HttpStreamed(state))
    Error(failure) -> Error(http_failure(failure))
  }
}

fn http_failure(failure: http_messages.Failure) -> HttpFailure {
  case failure {
    http_messages.TimedOut -> HttpTimeout
    http_messages.TlsRefused -> HttpTls
    http_messages.NotConnected -> HttpUnreachable
    http_messages.Broken -> HttpBroken
  }
}

/// Standard input and output as a protocol of JSON lines needs them.
pub fn ready_stdio_for_protocol() -> Nil {
  stdio.ready_for_protocol()
}

/// The worker that Oban calls for every job of ours.
pub const queue_worker = "Ffi.Queue.Worker"

/// Where Oban connects. It has a pool of its own, apart from the one of
/// `storage`.
pub type QueueDatabase {
  QueueDatabase(
    host: String,
    port: Int,
    name: String,
    user: String,
    password: String,
    tls: QueueTls,
  )
}

/// How far the connection is protected. `TlsUnverified` encrypts and does not
/// check who answers.
pub type QueueTls {
  TlsVerified
  TlsUnverified
  TlsOff
}

/// `pause` gives the seconds to wait after an attempt with this number.
pub type QueuePlan {
  QueuePlan(
    connections: Int,
    rescue_after_ms: Int,
    rescue_every_ms: Int,
    look_every_ms: Int,
    pause: fn(Int) -> Int,
  )
}

/// One kind of job, one at a time on each node. `remaining_ms` gets the
/// milliseconds since the attempt began and gives what is left; at 0 the job
/// does not run and the attempt fails.
pub type Queue {
  Queue(
    name: String,
    remaining_ms: fn(Int) -> Int,
    run: fn(QueueJob) -> QueueAnswer,
  )
}

/// One attempt at a job. `attempt` counts from 1 up to `attempts`.
pub type QueueJob {
  QueueJob(key: String, payload: String, attempt: Int, attempts: Int)
}

/// What to do with the job. `Repeat` runs it again after a pause while attempts
/// are left, `Stop` never.
pub type QueueAnswer {
  Completed
  Repeat(reason: String)
  Stop(reason: String)
}

/// Why Oban did not start.
pub type QueueStartFailure =
  queue.StartFailure

/// The reason alone, without the name of the instance.
pub const queue_start_failure_to_string = queue.start_failure_to_string

/// Starts one instance of Oban on the schema `jobs`, linked to the caller. All
/// nodes give it the same name, and one VM gives each instance its own. Every
/// name becomes an atom, so names never come from users.
pub fn start_queues(
  instance: String,
  database: QueueDatabase,
  plan: QueuePlan,
  queues: List(Queue),
) -> Result(process.Pid, QueueStartFailure) {
  queue.start(instance, database, plan, queues)
}

/// The version of its tables that this Oban expects, whatever the database has.
pub const queue_schema_version = queue.schema_version

/// The first IPv4 address of a host, as this computer resolves its name.
pub const ipv4 = address.ipv4

pub const addresses = address.all

/// Why `download` has no answer.
pub type DownloadFailure {
  DownloadTooLarge
  DownloadFailed
}

/// A bounded GET to a checked address, see `ffi/download`.
pub fn download(
  url url: String,
  host host: String,
  limit limit: Int,
  timeout_ms timeout_ms: Int,
) -> Result(#(Int, BitArray), DownloadFailure) {
  download.get(url:, host:, limit:, timeout_ms:)
  |> result.map_error(fn(failure) {
    case failure {
      download.PastLimit -> DownloadTooLarge
      download.NoAnswer -> DownloadFailed
    }
  })
}

/// Why `inflate` has no bytes.
pub type InflateFailure {
  InflateTooLarge
  /// The stream is broken or cut off.
  InflateCorrupt
}

/// A bounded `zlib` inflate, see `ffi/inflate`.
pub fn inflate(
  bytes: BitArray,
  gzip gzip: Bool,
  limit limit: Int,
) -> Result(BitArray, InflateFailure) {
  inflate.inflate(bytes, gzip:, limit:)
  |> result.map_error(fn(failure) {
    case failure {
      inflate.PastLimit -> InflateTooLarge
      inflate.Corrupt -> InflateCorrupt
    }
  })
}

/// The next time that a cron expression names, after this one, both in seconds
/// since 1970 of one wall clock.
pub const cron_next_after = cron.next_after
