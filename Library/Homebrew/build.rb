# typed: strict
# frozen_string_literal: true

# This script is loaded by formula_installer as a separate instance.
# Thrown exceptions are propagated back to the parent process over a pipe

raise "#{__FILE__} must not be loaded via `require`." if $PROGRAM_NAME != __FILE__

old_trap = trap("INT") { exit! 130 }

require_relative "global"
require "extend/ENV/super"
require "build_options"
require "keg"
require "extend/ENV"
require "cmd/install"
require "utils/fork"
require "utils/output"
require "utils/shell"
require "extend/pathname/write_mkpath_extension"

# A formula build.
class Build
  include Utils::Output::Mixin

  sig { returns(Formula) }
  attr_reader :formula

  sig { returns(T::Array[Dependency]) }
  attr_reader :deps

  sig { returns(Requirements) }
  attr_reader :reqs

  sig { returns(Homebrew::Cmd::InstallCmd::Args) }
  attr_reader :args

  sig { params(formula: Formula, options: Options, args: Homebrew::Cmd::InstallCmd::Args).void }
  def initialize(formula, options, args:)
    @formula = formula
    @formula.build = BuildOptions.new(options, formula.options)
    @args = args
    @deps = T.let([], T::Array[Dependency])
    @reqs = T.let(Requirements.new, Requirements)

    return if args.ignore_dependencies?

    @deps = expand_deps
    @reqs = expand_reqs
  end

  sig { params(dependent: Formula).returns(BuildOptions) }
  def effective_build_options_for(dependent)
    args  = dependent.build.used_options
    args |= Tab.for_formula(dependent).used_options
    BuildOptions.new(args, dependent.options)
  end

  sig { returns(Requirements) }
  def expand_reqs
    formula.recursive_requirements do |dependent, req|
      dependent = T.cast(dependent, Formula)
      build = effective_build_options_for(dependent)
      if req.prune_from_option?(build) || req.prune_if_build_and_not_dependent?(dependent, formula) || req.test?
        next Dependable::PRUNE
      end
    end
  end

  sig { returns(T::Array[Dependency]) }
  def expand_deps
    formula.recursive_dependencies do |dependent, dep|
      build = effective_build_options_for(T.cast(dependent, Formula))
      if dep.prune_from_option?(build) ||
         dep.prune_if_build_and_not_dependent?(T.cast(dependent, Formula), formula) ||
         (dep.test? && !dep.build?) || dep.implicit?
        next Dependable::PRUNE
      elsif dep.build?
        next Dependable::KEEP_BUT_PRUNE_RECURSIVE_DEPS
      end
    end
  end

  sig { void }
  def install
    formula_deps = deps.map(&:to_formula)
    keg_only_deps = formula_deps.select(&:keg_only?)
    run_time_deps = deps.reject(&:build?).map(&:to_formula)

    formula_deps.each do |dep|
      fixopt(dep) unless dep.opt_prefix.directory?
    end

    ENV.activate_extensions!(env: args.env)

    superenv_enabled = Superenv.enabled_for?(args.env)
    if superenv_enabled
      superenv = ENV
      superenv.keg_only_deps = keg_only_deps
      superenv.deps = formula_deps
      superenv.run_time_deps = run_time_deps
    end

    ENV.setup_build_environment(
      formula:,
      cc:            args.cc,
      build_bottle:  args.build_bottle?,
      bottle_arch:   args.bottle_arch,
      debug_symbols: args.debug_symbols?,
    )
    reqs.each do |req|
      req.modify_build_environment(
        env: args.env, cc: args.cc, build_bottle: args.build_bottle?, bottle_arch: args.bottle_arch,
      )
    end

    unless superenv_enabled
      keg_only_deps.each do |dep|
        ENV.prepend_path "PATH", dep.opt_bin.to_s
        ENV.prepend_path "PKG_CONFIG_PATH", "#{dep.opt_lib}/pkgconfig"
        ENV.prepend_path "PKG_CONFIG_PATH", "#{dep.opt_share}/pkgconfig"
        ENV.prepend_path "ACLOCAL_PATH", "#{dep.opt_share}/aclocal"
        ENV.prepend_path "CMAKE_PREFIX_PATH", dep.opt_prefix.to_s
        ENV.prepend "LDFLAGS", "-L#{dep.opt_lib}" if dep.opt_lib.directory?
        ENV.prepend "CPPFLAGS", "-I#{dep.opt_include}" if dep.opt_include.directory?
      end
    end

    new_env = {
      "TMPDIR" => HOMEBREW_TEMP.to_s,
      "TEMP"   => HOMEBREW_TEMP.to_s,
      "TMP"    => HOMEBREW_TEMP.to_s,
    }

    with_env(new_env) do
      if args.debug? && !Homebrew::EnvConfig.disable_debrew?
        require "debrew"
        formula.extend(Debrew::Formula)
      end

      formula.update_head_version

      staged = staging_path.present? && !fetch_phase?
      formula.brew(
        fetch:         false,
        keep_tmp:      args.keep_tmp?,
        debug_symbols: args.debug_symbols?,
        interactive:   args.interactive? && !fetch_phase?,
        staging_path:,
        staged:,
      ) do |_formula, staging|
        build_staged_formula(staging, staged:)
      end
    end
  end
end

require_relative "build/staging"

begin
  error_pipe = Utils.forked_child_error_pipe
  formula_path = ARGV.fetch(0)
  if formula_path.end_with?(".json")
    raise "build.rb received an API JSON file as the formula path: #{formula_path}. " \
          "This usually means the formula source was not downloaded from the API. " \
          "Try clearing the cache: rm -rf $(brew --cache)/api-source"
  end

  spec = ARGV.include?("--HEAD") ? :head : :stable
  # The parent passes the selected formula source, never a dependency name.
  formula = Formulary.from_path(formula_path, spec, flags: ARGV.grep(/^--/))
  args = Homebrew::Cmd::InstallCmd.new(formula:).args
  Context.current = args.context

  trap("INT", old_trap)

  options = Options.create(args.flags_only)
  build   = Build.new(formula, options, args:)

  build.install
# Any exception means the build did not complete.
# The `case` for what to do per-exception class is further down.
rescue Exception => e # rubocop:disable Lint/RescueException
  Utils.report_forked_child_error(error_pipe, e)
  exit! 1
end
