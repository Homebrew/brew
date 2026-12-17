# typed: strict
# frozen_string_literal: true

require "extend/ENV/shared"
require "development_tools"
require "utils/output"
require "extend/ENV/super/flags"
require "extend/ENV/super/setup"

# ### Why `superenv`?
#
# 1. Only specify the environment we need (*NO* LDFLAGS for cmake)
# 2. Only apply compiler-specific options when we are calling that compiler
# 3. Force all incpaths and libpaths into the cc instantiation (fewer bugs)
# 4. Cater toolchain usage to specific Xcode versions
# 5. Remove flags that we don't want or that will break builds
# 6. Simpler code
# 7. Simpler formulae that *just work*
# 8. Build-system agnostic configuration of the toolchain
module Superenv
  include SharedEnvExtension
  include Utils::Output::Mixin

  sig { returns(T::Array[Formula]) }
  def keg_only_deps = build_environment_state.keg_only_deps

  sig { params(deps: T::Array[Formula]).void }
  def keg_only_deps=(deps)
    build_environment_state(writable: true).keg_only_deps = deps
  end

  sig { returns(T::Array[Formula]) }
  def deps = build_environment_state.deps

  sig { params(deps: T::Array[Formula]).void }
  def deps=(deps)
    build_environment_state(writable: true).deps = deps
  end

  sig { returns(T::Array[Formula]) }
  def run_time_deps = build_environment_state.run_time_deps

  sig { params(deps: T::Array[Formula]).void }
  def run_time_deps=(deps)
    build_environment_state(writable: true).run_time_deps = deps
  end

  sig { params(base: Superenv).void }
  def self.extended(base)
    # Runtime signatures on the dependency setters resolve Formula on first call.
    require "formula"

    base.keg_only_deps = []
    base.deps = []
    base.run_time_deps = []
  end

  # The location of Homebrew's shims.
  #
  # @api public
  sig { returns(Pathname) }
  def self.shims_path
    HOMEBREW_SHIMS_PATH/"super"
  end

  sig { returns(T.nilable(Pathname)) }
  def self.bin; end

  sig { params(env: T.nilable(String)).returns(T::Boolean) }
  def self.enabled_for?(env)
    return false if env == "std"

    !bin.nil?
  end

  private

  sig { params(val: T.any(String, Pathname)).void }
  def cc=(val)
    super
    self["HOMEBREW_CC"] = val.to_s
  end

  sig { returns(String) }
  def determine_cxx
    determine_cc.to_s.gsub("gcc", "g++").gsub("clang", "clang++")
  end

  sig { returns(T::Array[Pathname]) }
  def homebrew_extra_paths
    # Reverse sort by version so that we prefer the newest when there are multiple.
    deps.select { |d| d.name.match? Version.formula_optionally_versioned_regex(:python) }
        .sort_by(&:version)
        .reverse
        .map { |d| d.opt_libexec/"bin" }
  end

  sig { returns(T::Array[Pathname]) }
  def homebrew_extra_pkg_config_paths
    []
  end

  sig { returns(T.nilable(PATH)) }
  def determine_pkg_config_libdir
    PATH.new(
      homebrew_extra_pkg_config_paths,
    ).existing
  end

  sig { returns(T::Array[Pathname]) }
  def homebrew_extra_isystem_paths
    []
  end

  sig { returns(T::Array[Pathname]) }
  def homebrew_extra_library_paths
    []
  end

  sig { returns(T::Array[Pathname]) }
  def homebrew_extra_cmake_include_paths
    []
  end

  sig { returns(T::Array[Pathname]) }
  def homebrew_extra_cmake_library_paths
    []
  end

  sig { returns(T::Array[Pathname]) }
  def homebrew_extra_cmake_frameworks_paths
    []
  end

  sig { returns(String) }
  def determine_make_jobs
    Homebrew::EnvConfig.make_jobs
  end

  sig { returns(String) }
  def determine_cccfg
    ""
  end
end

require "extend/os/extend/ENV/super"
