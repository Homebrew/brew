# typed: strict
# frozen_string_literal: true

require "find"
require "system_command"
require "utils/interrupts"

require "cacheable"
require "keg_relocate"
require "language/python"
require "lock_file"
require "pkg_version"
require "utils/output"
require "utils/path"

# Installation prefix of a formula.
class Keg
  extend T::Generic
  extend Cacheable
  include Utils::Output::Mixin
  include Utils::Path

  @must_exist_subdirectories = T.let(nil, T.nilable(T::Array[Pathname]))
  @must_exist_directories = T.let(nil, T.nilable(T::Array[Pathname]))
  @must_be_writable_directories = T.let(nil, T.nilable(T::Array[Pathname]))

  Cache = type_template { { fixed: T::Hash[Symbol, T.untyped] } }

  # Error for when a keg is already linked.
  class AlreadyLinkedError < RuntimeError
    sig { params(keg: Keg).void }
    def initialize(keg)
      super <<~EOS
        Cannot link #{keg.name}
        Another version is already linked: #{Utils::Path.resolved_path(keg.linked_keg_record)}
      EOS
    end
  end

  # Error for when a keg cannot be linked.
  class LinkError < RuntimeError
    sig { returns(Keg) }
    attr_reader :keg

    sig { returns(Pathname) }
    attr_reader :src, :dst

    sig { params(keg: Keg, src: Pathname, dst: Pathname, cause: Exception).void }
    def initialize(keg, src, dst, cause)
      @src = src
      @dst = dst
      @keg = keg
      @cause = cause
      super(cause.message)
      set_backtrace(cause.backtrace)
    end
  end

  # Error for when a file already exists or belongs to another keg.
  class ConflictError < LinkError
    sig { returns(String) }
    def suggestion
      conflict = Keg.for(dst)
    rescue NotAKegError, Errno::ENOENT
      "already exists. To remove it, run:\n  rm '#{dst}'\n"
    else
      <<~EOS
        is a symlink belonging to #{conflict.name}. You can unlink it:
          brew unlink #{conflict.name}
      EOS
    end

    sig { returns(String) }
    def to_s
      s = []
      s << "Could not symlink #{src}"
      s << "Target #{dst}" << suggestion
      s << <<~EOS
        To list all files that would be deleted, run:
          brew link --overwrite #{keg.name} --dry-run

        To force the link and overwrite all conflicting files, run:
          brew link --overwrite #{keg.name}
      EOS
      s.join("\n")
    end
  end

  # Error for when a directory is not writable.
  class DirectoryNotWritableError < LinkError
    sig { returns(String) }
    def to_s
      <<~EOS
        Could not symlink #{src}
        #{dst.dirname} is not writable.
      EOS
    end
  end

  sig { returns(String) }
  attr_reader :name

  sig { returns(Pathname) }
  attr_reader :linked_keg_record, :opt_record

  extend Forwardable

  delegate [:abv, :disk_usage, :directory?, :exist?, :join, :find] => :path

  sig { returns(String) }
  def to_path = path.to_path

  sig { returns(Integer) }
  def hash = path.hash

  sig { params(other: T.any(String, Pathname)).returns(Pathname) }
  def /(other) = path/other

  sig { params(new_path: Pathname).returns(Integer) }
  def rename(new_path) = path.rename(new_path.to_s)

  sig { params(path: Pathname).void }
  def initialize(path)
    path = resolved_path(path) if path.to_s.start_with?("#{HOMEBREW_PREFIX}/opt/")
    raise "#{path} is not a valid keg" if path.parent.parent.realpath != HOMEBREW_CELLAR.realpath
    raise "#{path} is not a directory" unless path.directory?

    @path = path
    @name = T.let(path.parent.basename.to_s, String)
    linked_keg_record = HOMEBREW_LINKED_KEGS/name
    @linked_keg_record = T.let(linked_keg_record, Pathname)
    opt_record = HOMEBREW_PREFIX/"opt/#{name}"
    @opt_record = T.let(opt_record, Pathname)
    @oldname_opt_records = T.let([], T::Array[Pathname])
    @require_relocation = T.let(false, T::Boolean)
    @overwritten_cask_symlinks = T.let({}, T::Hash[Pathname, [String, Pathname]])
    @cask_symlink_tokens = T.let(nil, T.nilable(T::Hash[Pathname, String]))
  end

  sig { returns(Pathname) }
  def rack
    path.parent
  end

  sig { returns(String) }
  def to_s = path.to_s

  sig { returns(String) }
  def inspect
    "#<#{self.class.name}:#{path}>"
  end

  sig { params(other: T.anything).returns(T::Boolean) }
  def ==(other)
    case other
    when Keg
      instance_of?(other.class) && path == other.path
    else
      false
    end
  end
  alias eql? ==

  sig { returns(T::Boolean) }
  def require_relocation? = @require_relocation

  sig { void }
  def require_relocation!
    @require_relocation = true
  end

  sig { params(_block: T.proc.void).void }
  def lock(&_block)
    FormulaLock.new(name).with_lock do
      oldname_locks = oldname_opt_records.map do |record|
        FormulaLock.new(record.basename.to_s)
      end
      oldname_locks.each(&:lock)
      yield
    ensure
      oldname_locks&.each(&:unlock)
    end
  end

  sig { void }
  def prepare_debug_symbols; end

  sig { void }
  def consistent_reproducible_symlink_permissions!; end

  sig { returns(T::Array[String]) }
  def aliases
    # Sandboxed builds can write the tab, so ignore aliases that would escape `opt`.
    (tab.aliases || []).reject { |a| a.include?("/") || Utils::INVALID_PATH_COMPONENTS.include?(a) }
  end

  sig { returns(T::Array[Pathname]) }
  def binary_executable_or_library_files
    []
  end

  sig { params(file: String).void }
  def codesign_patched_binary(file); end

  sig { params(files: T::Array[Pathname]).void }
  def codesign_patched_binaries(files); end

  protected

  sig { returns(Pathname) }
  attr_reader :path
end

require_relative "keg/directories"
require_relative "keg/installation"
require_relative "keg/removal"
require_relative "keg/link"
require_relative "keg/cleanup"
require_relative "keg/symlinks"
require_relative "keg/linking"

require "extend/os/keg"
