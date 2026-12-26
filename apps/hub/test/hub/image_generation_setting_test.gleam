import gleam/dict
import gleam/list
import gleam/option.{type Option, None, Some}
import hub/company.{type Problem, Invalid, Missing}
import hub/image_generation_setting
import hub/support
import model_media

fn all() -> List(#(String, String)) {
  [
    #("KUMONREN_IMAGE_GENERATION_URL", "https://images.example/v1"),
    #("KUMONREN_IMAGE_GENERATION_KEY", "image-key"),
    #("KUMONREN_IMAGE_GENERATION_MODEL", "painter-1"),
    #("KUMONREN_IMAGE_GENERATION_PRICE", "40000"),
    #("KUMONREN_PRICE_VERSION", "test-1"),
  ]
}

fn read(
  settings: List(#(String, String)),
) -> Result(Option(model_media.Drawer), Problem) {
  image_generation_setting.read(support.reader(dict.from_list(settings)), [
    "secret-of-the-hub",
  ])
}

pub fn all_of_them_or_none_test() -> Nil {
  let assert Ok(Some(_)) = read(all())
  assert read([]) == Ok(None)
  // Compose passes empty values.
  assert read([#("KUMONREN_IMAGE_GENERATION_URL", "")]) == Ok(None)
  list.each(list.take(all(), 4), fn(setting) {
    assert read(list.key_set(all(), setting.0, "")) == Error(Missing(setting.0))
  })
}

pub fn a_value_that_cannot_be_used_is_named_test() -> Nil {
  list.each(
    [
      #("KUMONREN_IMAGE_GENERATION_URL", "images.example"),
      #("KUMONREN_IMAGE_GENERATION_KEY", "secret-of-the-hub"),
      #("KUMONREN_IMAGE_GENERATION_MODEL", "a model"),
      #("KUMONREN_IMAGE_GENERATION_PRICE", "0"),
      #("KUMONREN_IMAGE_GENERATION_PRICE", "0.04"),
    ],
    fn(bad) {
      assert read(list.key_set(all(), bad.0, bad.1)) == Error(Invalid(bad.0))
    },
  )
}
