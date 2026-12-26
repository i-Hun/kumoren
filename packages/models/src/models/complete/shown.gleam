//// A provider that showed any text cannot subsequently claim a refusal
//// without output. The stream may call show in a process of its own.

import gleam/erlang/process
import gleam/option.{type Option, None, Some}
import models/complete/series
import models/domain
import models/ports

pub fn guard(
  provider: ports.Provider,
  spare: Option(series.Spare),
  show: Option(fn(String, String) -> Result(Nil, ports.NotShown)),
) -> ports.Provider {
  case spare, show {
    None, _ | _, None -> provider
    Some(_), Some(show) ->
      ports.Provider(fn(request) {
        let parts = process.new_subject()
        let watched = fn(text) {
          case text {
            "" -> Nil
            _ -> process.send(parts, Nil)
          }
          show(request.request_id, text)
        }
        let answer =
          provider.send(ports.Request(..request, show: Some(watched)))
        case answer, drain(parts, False) {
          Error(ports.Interrupted(domain.Refused(..))), True
          | Error(ports.Interrupted(domain.NotConnected)), True
          -> Error(ports.Interrupted(domain.Lost("partial_reply")))
          Error(ports.Interrupted(domain.Lost(_))), _
          | Error(ports.Interrupted(domain.Unusable(_))), _
          | Error(ports.Interrupted(domain.Refused(..))), False
          | Error(ports.Interrupted(domain.NotConnected)), False
          | Ok(_), _
          -> answer
        }
      })
  }
}

fn drain(parts: process.Subject(Nil), shown: Bool) -> Bool {
  case process.receive(parts, 0) {
    Ok(Nil) -> drain(parts, True)
    Error(Nil) -> shown
  }
}
