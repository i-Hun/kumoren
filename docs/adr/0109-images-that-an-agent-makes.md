# ADR-0109: An agent makes images with a server of the company

Status: proposed 2026-12-26, together with its code. Needed by [#458](https://github.com/i-Hun/kumonren/issues/458). Refines [ADR-0042](0042-models-through-agentgateway-and-litellm.md) for images.

## Context
A person asks for a picture and expects it as a file. A server that makes images is billed per image, not by tokens.

## Decision
- A turn has the tool `generate_image` when `KUMONREN_IMAGE_GENERATION_URL`, `_KEY`, `_MODEL` and `_PRICE` are set, the price in microdollars per image. A written agent has it only if it names it.
- The hub sends the description to the OpenAI-compatible `/images/generations` under that URL, with its own key, not through agentgateway. It takes the image from the reply (`b64_json`) and fetches no address.
- The image is a file that the agent gives to the person ([ADR-0058](0058-files-of-a-conversation.md)): the web lists it and a chat posts it after the answer. It needs no sandbox.
- The hub reserves the price, sends once and settles. It counts against the limits of the person, their teams, the key and the turn.
- A call that is run again after a crash finds the file that it made. If the request was sent and no file is there, it is not sent again.
- No person is asked first: the description goes to a server of the company, as a model request does.

## Alternatives
- **Through agentgateway.** It checks the token of a turn and serves chat. An operator who has images behind a gateway names its address here.
- **A table for images that were made.** The files of the conversation already hold them.
- **Edits of an existing image.** Another request shape and another price, and nobody has asked for it.

## Consequences
- A server that answers only with an address of an image, or has another interface, needs an adapter.
- Without an answer the price stays held, as for a model request.
- One price for every image: size and quality are those of the server.
- Not tried on a real image server.
