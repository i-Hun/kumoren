//// The paid servers for what is not a model turn: for sound and images. Each
//// is there only when the operator set it up.

import gleam/option.{type Option}
import gleam/result
import hub/company.{type Problem}
import hub/image_generation_setting
import hub/speech_setting
import hub/transcription_setting
import model_media
import models

pub type Media {
  Media(
    /// Who writes down a recording, or no dictation.
    transcriber: Option(models.Transcriber),
    /// Who makes images, or no agent does.
    drawer: Option(model_media.Drawer),
    /// Who reads text aloud, or nobody does.
    speaker: Option(model_media.Speaker),
  )
}

pub fn read(
  get: fn(String) -> Option(String),
  other_secrets: List(String),
) -> Result(Media, Problem) {
  use transcriber <- result.try(transcription_setting.read(get, other_secrets))
  use drawer <- result.try(image_generation_setting.read(get, other_secrets))
  use speaker <- result.map(speech_setting.read(get, other_secrets))
  Media(transcriber:, drawer:, speaker:)
}
