# typed: strict
# frozen_string_literal: true

require "system_command"

module UnpackStrategy
  # Strategy for unpacking tar archives.
  class Tar
    include UnpackStrategy
    extend SystemCommand::Mixin

    sig { override.returns(T::Array[String]) }
    def self.extensions
      [
        ".tar",
        ".tbz", ".tbz2", ".tar.bz2",
        ".tgz", ".tar.gz",
        ".tar.lz",
        ".tlzma", ".tar.lzma",
        ".txz", ".tar.xz",
        ".tzst", ".tar.zst",
        ".crate"
      ]
    end

    sig { override.params(path: Path).returns(T::Boolean) }
    def self.can_extract?(path)
      return true if path.magic_number.match?(/\A.{257}ustar/n)

      return false unless [Bzip2, Gzip, Lzip, Xz, Zstd].any? { |s| s.can_extract?(path) }

      # Check if `tar` can list the contents, then it can also extract it.
      stdout, _, status = system_command("tar", args: ["--list", "--file", path], print_stderr: false).to_a
      (status.success? && !stdout.empty?) || false
    end

    sig { override.returns(T.any(T::Array[Cask::Cask], T::Array[Formula])) }
    def dependencies
      decompressor&.dependencies || []
    end

    sig { override.returns(T.nilable(String)) }
    def retained_formula_dependency
      strategy = compression_strategy
      return unless (name = strategy&.formula_dependency)
      return name if strategy == Zstd
      return if DependencyCollector.tar_has_builtin_decompressors?

      # GNU tar tries lzma before falling back to xz.
      executable = which("lzma") if strategy == Lzma
      formula_for_command(name, executable:)
    end

    private

    sig { returns(T.nilable(UnpackStrategyType)) }
    def compression_strategy
      [Xz, Bzip2, Lzip, Lzma, Zstd].find { |strategy| strategy.can_extract?(path) }
    end

    sig { returns(T.nilable(T.any(Bzip2, Xz, Zstd))) }
    def decompressor
      strategy = compression_strategy
      return Zstd.new(path) if strategy == Zstd
      return Xz.new(path) if strategy == Xz && DependencyCollector.tar_needs_xz_dependency?

      Bzip2.new(path) if strategy == Bzip2 && DependencyCollector.tar_needs_bzip2_dependency?
    end

    sig { override.params(unpack_dir: Pathname, basename: Pathname, verbose: T::Boolean).void }
    def extract_to_dir(unpack_dir, basename:, verbose:)
      Dir.mktmpdir("homebrew-tar", temporary_directory.to_s) do |tmpdir|
        tar_path = if (extractor = decompressor)
          dir = Pathname(tmpdir)
          extractor.extract(to: dir, verbose:)
          dir.children.fetch(0)
        else
          path
        end

        system_command! "tar",
                        args:    ["--extract", "--no-same-owner",
                                  "--file", tar_path,
                                  "--directory", unpack_dir],
                        # Keep tar diagnostics in English so that `unpack_strategy.rb` can
                        # recognize out-of-space errors, while using a UTF-8 character set so
                        # that archives containing non-ASCII paths can be extracted.
                        env:     { "LC_ALL" => "en_US.UTF-8" },
                        verbose:
      end
    end
  end
end
