# typed: strict
# frozen_string_literal: true

require "mktemp"
autoload :Sandbox, "sandbox"
require "system_command"
require "unpack_strategy/path"
require "utils/output"
require "utils/path"
require "unpack_strategy/detect"
require "unpack_strategy/nesting"

# Module containing all available strategies for unpacking archives.
module UnpackStrategy
  extend T::Helpers
  extend Utils::Output::Mixin
  include SystemCommand::Mixin
  include Utils::Output::Mixin

  abstract!

  requires_ancestor { Kernel }

  UnpackStrategyType = T.type_alias { T.all(T::Class[UnpackStrategy], UnpackStrategy::ClassMethods) }

  DEPRECATED_STRATEGY_REPLACEMENTS = T.let({
    "UnpackStrategy::Air"    => "an `app` or `pkg` Cask artifact",
    "UnpackStrategy::Bazaar" => "UnpackStrategy::Git or a stable archive URL",
    "UnpackStrategy::Cab"    => "UnpackStrategy::GenericUnar",
    "UnpackStrategy::Lha"    => "UnpackStrategy::GenericUnar",
    "UnpackStrategy::Lzma"   => "UnpackStrategy::Xz",
    "UnpackStrategy::Pax"    => "UnpackStrategy::Tar",
    "UnpackStrategy::Rar"    => "UnpackStrategy::GenericUnar",
    "UnpackStrategy::Sit"    => "UnpackStrategy::GenericUnar",
    "UnpackStrategy::Xar"    => "UnpackStrategy::GenericUnar",
  }.freeze, T::Hash[String, String])
  private_constant :DEPRECATED_STRATEGY_REPLACEMENTS

  module ClassMethods
    extend T::Helpers

    abstract!

    sig { abstract.returns(T::Array[String]) }
    def extensions; end

    sig { abstract.params(path: Path).returns(T::Boolean) }
    def can_extract?(path); end
  end

  mixes_in_class_methods(ClassMethods)

  sig { returns(Path) }
  attr_reader :path

  sig { returns(T::Boolean) }
  attr_reader :merge_xattrs

  # Parent directory for nested archive staging and tar decompression.
  sig { returns(Pathname) }
  attr_reader :temporary_directory

  sig {
    params(path: T.any(String, Pathname), ref_type: T.nilable(Symbol), ref: T.nilable(String),
           merge_xattrs: T::Boolean, temporary_directory: Pathname).void
  }
  def initialize(path, ref_type: nil, ref: nil, merge_xattrs: false, temporary_directory: HOMEBREW_TEMP)
    resolved_path = Path.new(Pathname(path).expand_path)
    @path = T.let(resolved_path, Path)
    @ref_type = ref_type
    @ref = ref
    @merge_xattrs = merge_xattrs
    @temporary_directory = temporary_directory
  end

  sig { abstract.params(unpack_dir: Pathname, basename: Pathname, verbose: T::Boolean).void }
  def extract_to_dir(unpack_dir, basename:, verbose:); end
  private :extract_to_dir

  sig {
    params(
      to: T.nilable(Pathname), basename: T.nilable(T.any(String, Pathname)), verbose: T::Boolean,
    ).void
  }
  def extract(to: nil, basename: nil, verbose: false)
    basename ||= path.basename
    unpack_dir = Pathname(to || Dir.pwd).expand_path
    unpack_dir.mkpath
    # Mount disk images outside the extraction sandbox; Dmg::Mount sandboxes the copy.
    if !is_a?(Dmg) && Sandbox.isolate_operation?
      if Sandbox.disclaims_tcc_responsibility? && path.file? && path.stat.dev != temporary_directory.stat.dev
        # Disclaimed workers cannot inherit TCC access to external volumes.
        Dir.mktmpdir("homebrew-unpack", temporary_directory.to_s) do |tmpdir|
          FileUtils.cp path, tmpdir, preserve: true
          self.class.new(Pathname(tmpdir)/path.basename, ref_type: @ref_type, ref: @ref, merge_xattrs:,
                         temporary_directory:).extract(to: unpack_dir, basename:, verbose:)
        end
        return
      end

      move = is_a?(Directory) && move?
      Sandbox.operation(
        "extract",
        JSON.generate(strategy: self.class.name, path: path.to_s, to: unpack_dir.to_s, basename: basename.to_s,
                      verbose:, ref_type: @ref_type, ref: @ref, merge_xattrs:, move:),
        read_paths: [path], write_paths: [unpack_dir, *(path if move)], temporary_directory:,
      )
      return
    end

    extract_to_dir(unpack_dir, basename: Pathname(basename), verbose:)
  rescue Errno::ENOSPC, ErrorDuringExecution => e
    raise if e.is_a?(ErrorDuringExecution) && e.stderr.exclude?("No space left on device")

    raise ExtractionDiskSpaceError, <<~EOS
      Not enough disk space to extract:
        #{path}
      Free up space on the filesystems containing these directories:
        #{unpack_dir}
        #{temporary_directory}
      Then try again.
    EOS
  end

  sig { returns(T.any(T::Array[Cask::Cask], T::Array[Formula])) }
  def dependencies
    []
  end

  # Helper method for iterating over directory trees.
  sig {
    params(
      pathname: Pathname,
      _block:   T.proc.params(path: Pathname).void,
    ).void
  }
  def each_directory(pathname, &_block)
    pathname.find do |path|
      yield path if !path.symlink? && path.directory?
    end
  end
end

require "unpack_strategy/air"
require "unpack_strategy/bazaar"
require "unpack_strategy/bzip2"
require "unpack_strategy/cab"
require "unpack_strategy/compress"
require "unpack_strategy/cvs"
require "unpack_strategy/directory"
require "unpack_strategy/dmg"
require "unpack_strategy/executable"
require "unpack_strategy/fossil"
require "unpack_strategy/generic_unar"
require "unpack_strategy/git"
require "unpack_strategy/gzip"
require "unpack_strategy/jar"
require "unpack_strategy/lha"
require "unpack_strategy/lua_rock"
require "unpack_strategy/lzip"
require "unpack_strategy/lzma"
require "unpack_strategy/mercurial"
require "unpack_strategy/microsoft_office_xml"
require "unpack_strategy/otf"
require "unpack_strategy/p7zip"
require "unpack_strategy/pax"
require "unpack_strategy/pkg"
require "unpack_strategy/rar"
require "unpack_strategy/self_extracting_executable"
require "unpack_strategy/sit"
require "unpack_strategy/subversion"
require "unpack_strategy/tar"
require "unpack_strategy/ttf"
require "unpack_strategy/uncompressed"
require "unpack_strategy/xar"
require "unpack_strategy/xz"
require "unpack_strategy/zip"
require "unpack_strategy/zstd"
