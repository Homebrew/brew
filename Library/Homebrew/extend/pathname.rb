# typed: strict
# frozen_string_literal: true

require "system_command"
require "extend/pathname/disk_usage_extension"
require "extend/pathname/eager_initialize_extension"
require "extend/pathname/observer_pathname_extension"
require "extend/pathname/write_mkpath_extension"
require "utils/output"
require "utils/path"

# Stubs needed to keep Sorbet happy.
# rubocop:disable Style/OneClassPerFile

# {Pathname} extension for dealing with Mach-O files.
module MachOShim; end

# {Pathname} extension for dealing with ELF files.
module ELFShim; end

# @api private
module BinaryPathname
  sig { params(path: T.any(Pathname, String, MachOShim, ELFShim)).returns(T.any(MachOShim, ELFShim)) }
  def self.wrap(path) = raise(NotImplementedError)
end

# Homebrew extends Ruby's `Pathname` to make our code more readable.
# @see https://ruby-doc.org/stdlib-2.6.3/libdoc/pathname/rdoc/Pathname.html Ruby's Pathname API
# TODO: move all of these to other modules e.g. Utils.
class Pathname
  include SystemCommand::Mixin
  include DiskUsageExtension
  include Utils::Output::Mixin
  prepend EagerInitializeExtension

  sig { void }
  def self.activate_extensions!
    Pathname.prepend(WriteMkpathExtension)
  end

  # Extended to support common double extensions.
  #
  # @api public
  sig { returns(String) }
  def extname
    basename = File.basename(self)

    bottle_ext, = HOMEBREW_BOTTLES_EXTNAME_REGEX.match(basename).to_a
    return bottle_ext if bottle_ext

    archive_ext = basename[/(\.(?:tar|cpio|pax)\.(?:gz|bz2|lz|xz|zst|Z))\Z/, 1]
    return archive_ext if archive_ext

    # Don't treat version numbers as extname.
    return "" if basename.match?(/\b\d+\.\d+[^.]*\Z/) && !basename.end_with?(".7z")

    File.extname(basename)
  end

  # For filetypes we support, returns basename without extension.
  #
  # @api public
  sig { returns(String) }
  def stem
    File.basename(self, extname)
  end

  sig { returns(Version) }
  def version
    require "version"
    Version.parse(basename)
  end

  sig { returns(T::Boolean) }
  def text_executable?
    Utils::Output.odeprecated "Pathname#text_executable?", "Utils::Path.text_executable?"
    Utils::Path.text_executable?(self)
  end

  # Change to this directory, optionally executing the given block.
  #
  # @api public
  sig {
    type_parameters(:U).params(
      _block: T.proc.params(path: Pathname).returns(T.type_parameter(:U)),
    ).returns(T.type_parameter(:U))
  }
  def cd(&_block)
    Dir.chdir(self) { yield self }
  end

  # Get all sub-directories of this directory.
  #
  # @api public
  sig { returns(T::Array[Pathname]) }
  def subdirs
    children.select(&:directory?)
  end

  sig { returns(Pathname) }
  def resolved_path
    Utils::Output.odeprecated "Pathname#resolved_path", "Utils::Path.resolved_path"
    Utils::Path.resolved_path(self)
  end

  sig { returns(T::Boolean) }
  def resolved_path_exists?
    Utils::Output.odeprecated "Pathname#resolved_path_exists?", "Utils::Path.resolved_path_exists?"
    Utils::Path.resolved_path_exists?(self)
  end

  sig { returns(T::Boolean) }
  def binary_executable?
    false
  end

  sig { returns(T::Boolean) }
  def mach_o_bundle?
    false
  end

  sig { returns(T::Boolean) }
  def dylib?
    false
  end

  sig { params(_wanted_arch: Symbol).returns(T::Boolean) }
  def arch_compatible?(_wanted_arch)
    true
  end

  sig { returns(T::Array[String]) }
  def rpaths
    []
  end
end

require_relative "pathname/installation"
require_relative "pathname/scripts"
require_relative "pathname/files"
# rubocop:enable Style/OneClassPerFile
#
require "extend/os/pathname"
