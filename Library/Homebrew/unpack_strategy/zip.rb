# typed: strict
# frozen_string_literal: true

module UnpackStrategy
  # Strategy for unpacking ZIP archives.
  class Zip
    include UnpackStrategy

    sig { override.returns(T::Array[String]) }
    def self.extensions
      [".zip"]
    end

    sig { override.params(path: Path).returns(T::Boolean) }
    def self.can_extract?(path)
      path.magic_number.match?(/\APK(\003\004|\005\006)/n)
    end

    sig { override.returns(T::Array[Formula]) }
    def dependencies
      return [] if which("unzip")

      [Formula["unzip"]]
    end

    private

    sig {
      override.params(unpack_dir: Pathname, basename: Pathname, verbose: T::Boolean)
              .returns(SystemCommand::Result)
    }
    def extract_to_dir(unpack_dir, basename:, verbose:)
      odebug "in unpack_strategy, zip, extract_to_dir, verbose: #{verbose.inspect}"

      with_env(TZ: "UTC") do
        quiet_flags = verbose ? [] : ["-qq"]
        result = path.with_literal_name(temporary_directory:) do |archive|
          system_command! "unzip",
                          args:         [*quiet_flags, "-o", archive, "-d", unpack_dir],
                          env:          { "PATH" => PATH.new(ENV.fetch("PATH"),
                                                             Utils::Path.formula_opt_bin("unzip")) },
                          verbose:,
                          print_stderr: false
        end

        FileUtils.rm_rf unpack_dir/"__MACOSX"

        result
      end
    end
  end
end

require "extend/os/unpack_strategy/zip"
