# typed: strict
# frozen_string_literal: true

require "mktemp"
autoload :DependencyCollector, "dependency_collector"
autoload :Sandbox, "sandbox"
require "system_command"
require "unpack_strategy/path"
require "utils/output"
require "utils/path"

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

    # Allow cleanup to identify the extractor without a download or formula lookup.
    sig { returns(T.nilable(String)) }
    def formula_dependency = nil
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
    return [] unless (name = self.class.formula_dependency)

    @dependencies ||= T.let([Formula[name]], T.nilable(T::Array[Formula]))
  end

  # The formula to keep for upgrades, even if its command is already on PATH.
  sig { returns(T.nilable(String)) }
  def retained_formula_dependency = self.class.formula_dependency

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

  sig { returns(T::Array[UnpackStrategyType]) }
  def self.strategies
    @strategies ||= T.let([
      Tar, # Needs to be before Bzip2/Gzip/Xz/Lzma/Zstd.
      Pax,
      Gzip,
      Dmg, # Needs to be before Bzip2/Xz/Lzma.
      Lzma,
      Xz,
      Zstd,
      Lzip,
      Air, # Needs to be before `Zip`.
      Jar, # Needs to be before `Zip`.
      LuaRock, # Needs to be before `Zip`.
      MicrosoftOfficeXml, # Needs to be before `Zip`.
      Zip,
      Pkg, # Needs to be before `Xar`.
      Xar,
      Ttf,
      Otf,
      Git,
      Mercurial,
      Subversion,
      Cvs,
      SelfExtractingExecutable, # Needs to be before `Cab`.
      Cab,
      Executable,
      Bzip2,
      Fossil,
      Bazaar,
      Compress,
      P7Zip,
      Sit,
      Rar,
      Lha,
    ].freeze, T.nilable(T::Array[UnpackStrategyType]))
  end
  private_class_method :strategies

  sig { params(name: String).returns(UnpackStrategyType) }
  def self.from_name(name)
    [*strategies, Directory, Dmg::Mount, Uncompressed].find { |strategy| strategy.name == name } ||
      raise(ArgumentError, "Unknown unpack strategy: #{name}")
  end

  sig { params(type: Symbol).returns(T.nilable(UnpackStrategyType)) }
  def self.from_type(type)
    odeprecated "the `:seven_zip` container type", ":p7zip" if type == :seven_zip

    type = {
      naked:     :uncompressed,
      nounzip:   :uncompressed,
      seven_zip: :p7zip,
    }.fetch(type, type)

    begin
      # The strategy class name is derived dynamically from the type.
      # rubocop:disable Sorbet/ConstantsFromStrings
      const_get(type.to_s.split("_").map(&:capitalize).join.gsub(/\d+[a-z]/, &:upcase))
      # rubocop:enable Sorbet/ConstantsFromStrings
    rescue NameError
      nil
    end
  end

  sig { params(extension: String).returns(T.nilable(UnpackStrategyType)) }
  def self.from_extension(extension)
    strategies.sort_by { |s| -(s.extensions.map(&:length).max || 0) }
              .find { |s| extension.end_with?(*s.extensions) }
  end

  sig { params(path: Path).returns(T.nilable(UnpackStrategyType)) }
  def self.from_magic(path)
    strategies.find { |s| s.can_extract?(path) }
  end

  sig {
    params(path: Pathname, prioritize_extension: T::Boolean, type: T.nilable(Symbol), ref_type: T.nilable(Symbol),
           ref: T.nilable(String), merge_xattrs: T::Boolean, temporary_directory: Pathname).returns(UnpackStrategy)
  }
  def self.detect(path, prioritize_extension: false, type: nil, ref_type: nil, ref: nil, merge_xattrs: false,
                  temporary_directory: HOMEBREW_TEMP)
    path = Path.new(path)
    strategy = from_type(type) if type

    if prioritize_extension && path.extname.present?
      strategy ||= from_extension(path.extname)

      strategy ||= strategies.find { |s| (s < Directory || s == Fossil) && s.can_extract?(path) }
    else
      strategy ||= from_magic(path)
      strategy ||= from_extension(path.extname)
    end

    strategy ||= Uncompressed
    if (replacement = DEPRECATED_STRATEGY_REPLACEMENTS[strategy.to_s])
      odeprecated strategy.to_s, replacement
    end

    strategy.new(path, ref_type:, ref:, merge_xattrs:, temporary_directory:)
  end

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

  private

  # A linked command and its opt path refer to the same executable.
  sig { params(name: String, executable: T.nilable(Pathname)).returns(T.nilable(String)) }
  def formula_for_command(name, executable: nil)
    executable ||= which(name)
    name if executable.nil? || File.identical?(executable, Utils::Path.formula_opt_bin(name)/executable.basename)
  end

  sig { abstract.params(unpack_dir: Pathname, basename: Pathname, verbose: T::Boolean).void }
  def extract_to_dir(unpack_dir, basename:, verbose:); end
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
