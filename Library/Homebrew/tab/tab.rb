# typed: strict
# frozen_string_literal: true

class Tab < AbstractTab
  Cache = type_template { { fixed: T::Hash[T.any(Pathname, String), T.untyped] } }

  # Check whether the formula was poured from a bottle.
  #
  # @api internal
  sig { returns(T.nilable(T::Boolean)) }
  attr_accessor :poured_from_bottle

  sig { returns(T.nilable(T::Boolean)) }
  attr_accessor :built_as_bottle

  sig { returns(T.nilable(String)) }
  attr_accessor :built_prefix

  sig { returns(T.nilable(T::Boolean)) }
  attr_accessor :padded_prefix

  # The formula in a local bottle has no bottle stanza to identify a relocatable cellar.
  sig { returns(T.nilable(T::Boolean)) }
  attr_accessor :bottle_relocatable

  sig { returns(T.nilable(T.any(String, Symbol))) }
  attr_accessor :stdlib

  sig { returns(T.nilable(T::Array[String])) }
  attr_accessor :aliases

  sig { params(used_options: T.nilable(T::Array[String])).returns(T.nilable(T::Array[String])) }
  attr_writer :used_options

  sig { params(unused_options: T.nilable(T::Array[String])).returns(T.nilable(T::Array[String])) }
  attr_writer :unused_options

  sig { params(compiler: T.nilable(T.any(String, Symbol))).returns(T.nilable(T.any(String, Symbol))) }
  attr_writer :compiler

  sig { params(source_modified_time: T.nilable(Integer)).returns(T.nilable(Integer)) }
  attr_writer :source_modified_time

  sig { returns(T.nilable(String)) }
  attr_reader :tapped_from

  sig { returns(T.nilable(T::Array[Pathname])) }
  attr_accessor :changed_files

  sig { returns(T.nilable(T::Array[Pathname])) }
  attr_accessor :linkage_files

  sig { returns(T.nilable(T::Array[Pathname])) }
  attr_accessor :binary_relocation_files

  # The prefix a poured bottle was built for, when it was patched in place.
  sig { returns(T.nilable(String)) }
  attr_accessor :relocated_build_prefix

  sig { returns(T.nilable(T::Array[Pathname])) }
  attr_accessor :relocated_files

  sig {
    params(
      poured_from_bottle:       T.nilable(T::Boolean),
      built_as_bottle:          T.nilable(T::Boolean),
      built_prefix:             T.nilable(String),
      padded_prefix:            T.nilable(T::Boolean),
      bottle_relocatable:       T.nilable(T::Boolean),
      changed_files:            T.nilable(T::Array[T.any(Pathname, String)]),
      linkage_files:            T.nilable(T::Array[T.any(Pathname, String)]),
      binary_relocation_files:  T.nilable(T::Array[T.any(Pathname, String)]),
      relocated_build_prefix:   T.nilable(String),
      relocated_files:          T.nilable(T::Array[T.any(Pathname, String)]),
      stdlib:                   T.nilable(T.any(String, Symbol)),
      aliases:                  T.nilable(T::Array[String]),
      used_options:             T.nilable(T::Array[String]),
      unused_options:           T.nilable(T::Array[String]),
      compiler:                 T.nilable(T.any(String, Symbol)),
      source_modified_time:     T.nilable(Integer),
      tapped_from:              T.nilable(String),
      homebrew_version:         T.nilable(String),
      tabfile:                  T.nilable(T.any(Pathname, String)),
      loaded_from_api:          T.nilable(T::Boolean),
      loaded_from_internal_api: T.nilable(T::Boolean),
      installed_on_request:     T.nilable(T::Boolean),
      time:                     T.nilable(Integer),
      arch:                     T.nilable(T.any(String, Symbol)),
      source:                   T.nilable(T::Hash[String, T.untyped]),
      built_on:                 T.nilable(T::Hash[String, T.untyped]),
      runtime_dependencies:     RuntimeDependencies,
      rest:                     T.anything,
    ).void
  }
  def initialize(poured_from_bottle: nil, built_as_bottle: nil, built_prefix: nil, padded_prefix: nil,
                 bottle_relocatable: nil, changed_files: nil,
                 linkage_files: nil, binary_relocation_files: nil, relocated_build_prefix: nil,
                 relocated_files: nil, stdlib: nil, aliases: nil, used_options: nil, unused_options: nil,
                 compiler: nil, source_modified_time: nil, tapped_from: nil, homebrew_version: nil, tabfile: nil,
                 loaded_from_api: nil, loaded_from_internal_api: nil, installed_on_request: nil, time: nil,
                 arch: nil, source: nil, built_on: nil, runtime_dependencies: nil, **rest)
    @poured_from_bottle = poured_from_bottle
    @built_as_bottle = built_as_bottle
    @built_prefix = built_prefix
    @padded_prefix = padded_prefix
    @bottle_relocatable = bottle_relocatable
    @changed_files = T.let(file_paths(changed_files), T.nilable(T::Array[Pathname]))
    @linkage_files = T.let(file_paths(linkage_files), T.nilable(T::Array[Pathname]))
    @binary_relocation_files = T.let(file_paths(binary_relocation_files), T.nilable(T::Array[Pathname]))
    @relocated_build_prefix = relocated_build_prefix
    @relocated_files = T.let(file_paths(relocated_files), T.nilable(T::Array[Pathname]))
    @stdlib = stdlib
    @aliases = aliases
    @used_options = used_options
    @unused_options = unused_options
    @compiler = compiler
    @source_modified_time = source_modified_time
    @tapped_from = tapped_from

    super(homebrew_version:, tabfile:, loaded_from_api:, loaded_from_internal_api:, installed_on_request:, time:,
          arch:, source:, built_on:, runtime_dependencies:, **rest)
  end

  sig { returns(Symbol) }
  def spec
    spec = source["spec"].to_sym
    Formula.spec_syms.include?(spec) ? spec : :stable
  end

  sig { returns(T::Hash[String, T.untyped]) }
  def versions
    source["versions"]
  end

  sig { returns(T.nilable(Version)) }
  def stable_version
    versions["stable"]&.then { Version.new(it) }
  end

  sig { returns(T.nilable(Version)) }
  def head_version
    versions["head"]&.then { Version.new(it) }
  end

  sig { returns(Integer) }
  def version_scheme
    versions["version_scheme"] || 0
  end

  sig { returns(Time) }
  def source_modified_time
    Time.at(@source_modified_time || 0)
  end
end

require_relative "tab/creation"
require_relative "tab/lookup"
require_relative "tab/options"
require_relative "tab/output"
