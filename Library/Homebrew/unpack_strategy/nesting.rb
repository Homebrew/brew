# typed: strict
# frozen_string_literal: true

module UnpackStrategy
  sig {
    params(
      to:                   T.nilable(Pathname),
      basename:             T.nilable(T.any(String, Pathname)),
      verbose:              T::Boolean,
      prioritize_extension: T::Boolean,
    ).void
  }
  def extract_nestedly(to: nil, basename: nil, verbose: false, prioritize_extension: false)
    Mktemp.new("homebrew-unpack", parent: temporary_directory).run(chdir: false) do |unpack_dir|
      tmp_unpack_dir = unpack_dir.tmpdir
      raise "Failed to create a temporary directory to unpack #{path}" if tmp_unpack_dir.nil?

      if (nested = extract_for_nesting(to: tmp_unpack_dir, basename:, verbose:, prioritize_extension:))
        nested.extract_nestedly(to:, verbose:, prioritize_extension:)
      else
        Directory.new(tmp_unpack_dir, move: true).extract(to:, verbose:)
      end
    end
  end

  # Extract nested archives to a new staging directory owned by the caller.
  sig { params(to: Pathname, basename: Pathname, verbose: T::Boolean).void }
  def extract_to_staging(to:, basename:, verbose:)
    extract_nestedly(to:, basename:, verbose:)
  end

  # Extract one layer into an empty directory and return the strategy for a lone nested file.
  sig {
    params(to: Pathname, basename: T.nilable(T.any(String, Pathname)), verbose: T::Boolean,
           prioritize_extension: T::Boolean).returns(T.nilable(UnpackStrategy))
  }
  def extract_for_nesting(to:, basename:, verbose:, prioritize_extension: false)
    extract(to:, basename:, verbose:)
    raise "Extraction directory is a symlink: #{to}" if to.symlink?

    children = to.children
    if children.size == 1
      child = children.fetch(0)
      if !child.symlink? && !child.directory?
        return UnpackStrategy.detect(child, prioritize_extension:, temporary_directory:)
      end
    end

    # Ensure all extracted directories are writable.
    each_directory(to) do |path|
      next if path.writable?

      FileUtils.chmod "u+w", path, verbose:
    end
    nil
  end
  private :extract_for_nesting
end
