# typed: true
# frozen_string_literal: true

require "rubocop-rspec"
require "yaml"

RSpec.shared_context "with RSpec language config" do
  T.bind(self, T.class_of(RSpec::Core::ExampleGroup))

  # `brew style` merges rubocop-rspec's RSpec `Language` config but an isolated cop spec does
  # not, so load it from the gem's `default.yml`.
  let(:other_cops) do
    language_matcher_source, = RuboCop::RSpec::Language.instance_method(:include?).source_location
    language = YAML.safe_load_file(
      File.expand_path("../../../../config/default.yml", language_matcher_source),
      permitted_classes: [Regexp, Symbol], aliases: true,
    ).fetch("RSpec").fetch("Language")
    { "RSpec" => { "Language" => language } }
  end
end
