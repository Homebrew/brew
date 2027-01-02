# typed: strict
# frozen_string_literal: true

module UnpackStrategy
  # Strategy for unpacking archives with `unar`.
  class GenericUnar
    include UnpackStrategy

    sig { override.returns(T::Array[String]) }
    def self.extensions
      []
    end

    sig { override.params(_path: Path).returns(T::Boolean) }
    def self.can_extract?(_path)
      false
    end

    sig { override.returns(String) }
    def self.formula_dependency = "unar"

    private

    sig { override.params(unpack_dir: Pathname, basename: Pathname, verbose: T::Boolean).void }
    def extract_to_dir(unpack_dir, basename:, verbose:)
      system_command! "unar",
                      args:    [
                        "-force-overwrite", "-quiet", "-no-directory",
                        "-output-directory", unpack_dir, "--", path
                      ],
                      env:     Utils::Path.formula_opt_bin_env("unar"),
                      verbose:
    end
  end
end
