# typed: strict
# frozen_string_literal: true

require "utils/output"

require "compilers"
require "development_tools"

# Homebrew extends Ruby's `ENV` to make our code more readable.
# Implemented in {SharedEnvExtension} and either {Superenv} or
# {Stdenv} (depending on the build mode).
# @see Superenv
# @see Stdenv
# @see https://www.rubydoc.info/stdlib/Env Ruby's ENV API
module SharedEnvExtension
  extend T::Helpers
  include CompilerConstants
  include Utils::Output::Mixin

  requires_ancestor { Sorbet::Private::Static::ENVClass }

  autoload :State, "extend/ENV/state"
  private_constant :State

  require "extend/ENV/flags"
  require "extend/ENV/compiler"
  require "extend/ENV/variables"

  SANITIZED_VARS = %w[
    CDPATH CLICOLOR_FORCE
    CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH
    CC CXX OBJC OBJCXX CPP MAKE LD LDSHARED
    CFLAGS CXXFLAGS OBJCFLAGS OBJCXXFLAGS LDFLAGS CPPFLAGS
    MACOSX_DEPLOYMENT_TARGET SDKROOT DEVELOPER_DIR
    CMAKE_PREFIX_PATH CMAKE_INCLUDE_PATH CMAKE_FRAMEWORK_PATH
    GOBIN GOPATH GOROOT PERL_MB_OPT PERL_MM_OPT
    LIBRARY_PATH LD_LIBRARY_PATH LD_PRELOAD LD_RUN_PATH
    RUSTFLAGS
  ].freeze
  private_constant :SANITIZED_VARS

  sig { returns(T.nilable(String)) }
  def bottle_arch = build_environment_state.bottle_arch

  sig {
    params(
      formula:         T.nilable(Formula),
      cc:              T.nilable(String),
      build_bottle:    T.nilable(T::Boolean),
      bottle_arch:     T.nilable(String),
      testing_formula: T::Boolean,
      debug_symbols:   T.nilable(T::Boolean),
    ).void
  }
  def setup_build_environment(formula: nil, cc: nil, build_bottle: false, bottle_arch: nil, testing_formula: false,
                              debug_symbols: false)
    state = build_environment_state(writable: true)
    state.formula = formula
    state.cc = cc
    state.build_bottle = build_bottle
    state.bottle_arch = bottle_arch
    state.debug_symbols = debug_symbols
    state.testing_formula = testing_formula
    reset
    return unless formula

    self["RUSTC_WRAPPER"] = "#{HOMEBREW_SHIMS_PATH}/shared/rustc_wrapper"
    self["HOMEBREW_RUSTFLAGS"] = Hardware.rustflags_target_cpu(effective_arch)
  end

  sig { returns(T::Boolean) }
  def build_bottle? = build_environment_state.build_bottle == true

  sig { returns(T::Boolean) }
  def debug_symbols? = build_environment_state.debug_symbols == true

  sig { void }
  def reset
    SANITIZED_VARS.each { |k| delete(k) }
  end
  private :reset

  sig { returns(T::Hash[String, T.nilable(String)]) }
  def remove_cc_etc
    keys = %w[CC CXX OBJC OBJCXX LD CPP CFLAGS CXXFLAGS OBJCFLAGS OBJCXXFLAGS LDFLAGS CPPFLAGS]
    keys.to_h { |key| [key, delete(key)] }
  end

  sig { returns(Symbol) }
  def effective_arch
    if build_bottle? && (arch = bottle_arch)
      arch.to_sym
    else
      Hardware.oldest_cpu
    end
  end

  sig { void }
  def permit_arch_flags; end

  sig { returns(Integer) }
  def make_jobs
    Homebrew::EnvConfig.make_jobs.to_i
  end

  sig { void }
  def refurbish_args; end

  private

  sig { params(writable: T::Boolean).returns(State) }
  def build_environment_state(writable: false)
    return State.process if equal?(ENV)

    @build_environment_state ||= T.let(State.new, T.nilable(State))
    # Hash#dup copies instance variables but drops singleton methods, so detach
    # before writes to preserve the state of copies that have not been extended yet.
    @build_environment_state = @build_environment_state.dup if writable
    @build_environment_state
  end

  sig { params(_flags: T::Array[String], _map: T::Hash[Symbol, String]).void }
  def set_cpu_flags(_flags, _map = {}); end
end

require "extend/os/extend/ENV/shared"
