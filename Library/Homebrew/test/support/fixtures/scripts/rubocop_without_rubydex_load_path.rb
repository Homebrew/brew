# typed: true
# frozen_string_literal: true

# Runs `utils/rubocop.rb` as `$PROGRAM_NAME` without Rubydex on the load path,
# as on platforms that the standalone bundle's Rubydex gem was not built for.
# With `--uninstalled` as the first argument the gem cannot be found either.
require_relative "../../../../standalone"

$LOAD_PATH.reject! { |path| path.include?("/rubydex-") }
if ARGV.first == "--uninstalled"
  ARGV.shift
  Gem::Specification.singleton_class.prepend(Module.new do
    def find_by_name(name, *requirements)
      raise Gem::MissingSpecError.new(name, requirements) if name == "rubydex"

      super
    end
  end)
end

$PROGRAM_NAME = File.expand_path("../../../../utils/rubocop.rb", __dir__)
load $PROGRAM_NAME
