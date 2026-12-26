# ADR-0110: A voice message is a turn, and an answer can be heard

Status: proposed 2026-12-26, together with its code. Needed by [#458](https://github.com/i-Hun/kumonren/issues/458). Extends [ADR-0090](0090-dictation.md).

## Context
A person sends a voice message to the bot and expects an answer, also as sound. Dictation takes only WAV, because a recording is paid by its length, which has to be known before it is sent. Chats send voice as Ogg with Opus.

## Decision
- The transcriber also takes Ogg with Opus. The hub adds up the length from the packets that a server decodes, not from what the file states, and refuses anything but one whole stream of mono or stereo.
- A post of a chat without text with one `.ogg` file is a voice message: its words become the message, with a line that says so. It needs no sandbox, and the recording is not kept. Without dictation, or with another file, it is a file as before.
- The answer to such a message is posted as text and then as an MP3, when `KUMONREN_SPEECH_URL`, `_KEY`, `_MODEL`, `_VOICE` and `_PRICE` are set, the price in microdollars per million characters. The first 4096 characters are read.
- The web has **Listen** under an answer, on `POST /api/v1/speech`. Neither text nor sound is kept.
- The hub calls the OpenAI-compatible `/audio/speech` with its own key. It reserves the price, sends once and settles; it counts for the person and their teams, like dictation. A spoken answer of a turn is paid once.

## Alternatives
- **Convert to WAV in the hub.** It needs an audio decoder beside the hub.
- **The length that the chat states.** Not every chat states one, and it is not what the server hears.
- **Speak every answer.** It costs money that nobody asked for.

## Consequences
- The transcription server has to take Ogg.
- A spoken word such as "stop" or "approve" is a message, not a command, and answers no question of the agent.
- A crash between writing down and accepting a voice message pays it again; if the words then differ, the chat says that the post was already received.
- Voice messages of Slack (MP4 or WebM) stay files.
- Not tried with a real speech or transcription server, or in a real chat.
