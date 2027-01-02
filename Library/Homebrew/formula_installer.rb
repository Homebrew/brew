# typed: strict
# frozen_string_literal: true

require "utils/interrupts"

require "utils/text"

require "formula"
require "api/formula_bottle"
require "keg"
require "tab"
require "utils/bottles"
require "caveats"
require "cleaner"
require "formula_cellar_checks"
require "install_renamed"
require "sandbox"
require "development_tools"
require "cache_store"
require "download_queue"
require "linkage_checker"
require "messages"
require "mktemp"
require "package_manager_cache"
require "cask/caskroom"
require "cmd/install"
require "find"
require "utils/spdx"
require "deprecate_disable"
require "unlink"
require "service"
require "utils/fork"
require "utils/output"
require "utils/path"
require "utils/attestation"
require "utils/analytics"

# Installer for a formula.
# Installation phases share locks, rollback state and dependency bookkeeping.
class FormulaInstaller # rubocop:disable Metrics/ClassLength
  include FormulaCellarChecks
  include Utils::Output::Mixin
  include Utils::Path

  etc_var_dirs = [HOMEBREW_PREFIX/"etc", HOMEBREW_PREFIX/"var"]
  ETC_VAR_DIRS = T.let(etc_var_dirs.freeze, T::Array[Pathname])

  sig { override.returns(Formula) }
  attr_reader :formula

  sig { returns(T::Hash[String, T::Hash[String, String]]) }
  attr_reader :bottle_tab_runtime_dependencies

  sig { returns(Options) }
  attr_accessor :options

  sig { returns(T::Boolean) }
  attr_accessor :link_keg

  sig { returns(Homebrew::DownloadQueue) }
  attr_accessor :download_queue

  sig { params(ran_prelude: T::Boolean).void }
  attr_writer :ran_prelude

  sig {
    params(
      formula:                    Formula,
      download_queue:             Homebrew::DownloadQueue,
      link_keg:                   T.nilable(T::Boolean),
      installed_on_request:       T::Boolean,
      show_header:                T::Boolean,
      build_bottle:               T::Boolean,
      skip_post_install:          T::Boolean,
      skip_link:                  T::Boolean,
      force_bottle:               T::Boolean,
      bottle_arch:                T.nilable(String),
      ignore_deps:                T::Boolean,
      only_deps:                  T::Boolean,
      include_test_formulae:      T::Array[String],
      build_from_source_formulae: T::Array[String],
      env:                        T.nilable(String),
      git:                        T::Boolean,
      interactive:                T::Boolean,
      keep_tmp:                   T::Boolean,
      debug_symbols:              T::Boolean,
      cc:                         T.nilable(String),
      options:                    Options,
      force:                      T::Boolean,
      overwrite:                  T::Boolean,
      debug:                      T::Boolean,
      quiet:                      T::Boolean,
      verbose:                    T::Boolean,
    ).void
  }
  def initialize(
    formula,
    download_queue: Homebrew::DownloadQueue.default,
    link_keg: nil,
    installed_on_request: false,
    show_header: false,
    build_bottle: false,
    skip_post_install: false,
    skip_link: false,
    force_bottle: false,
    bottle_arch: nil,
    ignore_deps: false,
    only_deps: false,
    include_test_formulae: [],
    build_from_source_formulae: [],
    env: nil,
    git: false,
    interactive: false,
    keep_tmp: false,
    debug_symbols: false,
    cc: nil,
    options: Options.new,
    force: false,
    overwrite: false,
    debug: false,
    quiet: false,
    verbose: false
  )
    @formula = formula
    @env = env
    @force = force
    @overwrite = overwrite
    @keep_tmp = keep_tmp
    @debug_symbols = debug_symbols
    @installed_on_request = installed_on_request
    # `nil` uses the default and `false` must not link, so don't collapse them with `||=`.
    link_keg = !formula.keg_only? || auto_link_versioned_keg_only? if link_keg.nil?
    @link_keg = T.let(link_keg, T::Boolean)
    @show_header = show_header
    @ignore_deps = ignore_deps
    @only_deps = only_deps
    @build_from_source_formulae = build_from_source_formulae
    @build_bottle = build_bottle
    @skip_post_install = skip_post_install
    @deferred_signal = T.let(nil, T.nilable(SignalException))
    @skip_link = skip_link
    @bottle_arch = bottle_arch
    @formula.force_bottle ||= force_bottle
    @force_bottle = T.let(@formula.force_bottle, T::Boolean)
    @include_test_formulae = include_test_formulae
    @interactive = interactive
    @git = git
    @cc = cc
    @verbose = verbose
    @quiet = quiet
    @debug = debug
    @options = options
    @requirement_messages = T.let([], T::Array[String])
    @poured_bottle = T.let(false, T::Boolean)
    @fix_linkage_on_finish = T.let(true, T::Boolean)
    @start_time = T.let(nil, T.nilable(Time))
    @bottle_tab_runtime_dependencies = T.let({}.freeze, T::Hash[String, T::Hash[String, String]])
    @bottle_built_os_version = T.let(nil, T.nilable(String))
    @hold_locks = T.let(false, T::Boolean)
    @show_summary_heading = T.let(false, T::Boolean)
    @etc_var_preinstall = T.let([], T::Array[Pathname])
    @download_queue = download_queue
    @api_bottle = T.let(nil, T.nilable(Bottle))
    @api_bottle_loaded = T.let(false, T::Boolean)
    @selected_bottle = T.let(nil, T.nilable(Bottle))
    @enqueued_bottle_download = T.let(nil, T.nilable(Downloadable))

    # Take the original formula instance, which might have been swapped from an API instance to a source instance
    previously_fetched_formula = self.previously_fetched_formula
    @formula = previously_fetched_formula if previously_fetched_formula

    @ran_prelude_fetch_metadata = T.let(false, T::Boolean)
    @ran_prelude_fetch = T.let(false, T::Boolean)
    @ran_prelude = T.let(false, T::Boolean)
  end

  sig { returns(T::Boolean) }
  def debug? = @debug

  sig { returns(T::Boolean) }
  def debug_symbols? = @debug_symbols

  sig { returns(T::Boolean) }
  def force? = @force

  sig { returns(T::Boolean) }
  def force_bottle? = @force_bottle

  sig { returns(T::Boolean) }
  def git? = @git

  sig { returns(T::Boolean) }
  def ignore_deps? = @ignore_deps

  sig { returns(T::Boolean) }
  def installed_on_request? = @installed_on_request

  sig { returns(T::Boolean) }
  def interactive? = @interactive

  sig { returns(T::Boolean) }
  def keep_tmp? = @keep_tmp

  sig { returns(T::Boolean) }
  def only_deps? = @only_deps

  sig { returns(T::Boolean) }
  def overwrite? = @overwrite

  sig { returns(T::Boolean) }
  def quiet? = @quiet

  sig { returns(T::Boolean) }
  def show_header? = @show_header

  sig { returns(T::Boolean) }
  def show_summary_heading? = @show_summary_heading

  sig { returns(T::Boolean) }
  def verbose? = @verbose

  sig { returns(T::Set[Formula]) }
  def self.attempted
    @attempted ||= T.let(Set.new, T.nilable(T::Set[Formula]))
  end

  sig { returns(T::Set[Formula]) }
  def self.installed
    @installed ||= T.let(Set.new, T.nilable(T::Set[Formula]))
  end

  sig { returns(T::Set[Formula]) }
  def self.fetched
    @fetched ||= T.let(Set.new, T.nilable(T::Set[Formula]))
  end

  sig { returns(T::Boolean) }
  def build_from_source?
    @build_from_source_formulae.include?(formula.full_name)
  end

  sig { returns(T::Boolean) }
  def include_test?
    @include_test_formulae.include?(formula.full_name)
  end

  sig { returns(T::Boolean) }
  def build_bottle?
    @build_bottle.present?
  end

  sig { returns(T::Boolean) }
  def skip_post_install?
    @skip_post_install.present?
  end

  sig { returns(T::Boolean) }
  def skip_link?
    @skip_link.present?
  end

  sig { params(output_warning: T::Boolean).returns(T::Boolean) }
  def pour_bottle?(output_warning: false)
    return false if !formula.bottle_tag? && !formula.local_bottle_path
    return true  if force_bottle?
    return false if build_from_source? || build_bottle? || interactive?
    return false if @cc
    return false unless options.empty?

    unless formula.pour_bottle?
      if output_warning && formula.pour_bottle_check_unsatisfied_reason
        opoo <<~EOS
          Building #{formula.full_name} from source:
            #{formula.pour_bottle_check_unsatisfied_reason}
        EOS
      end
      return false
    end

    return true if formula.local_bottle_path

    bottle = selected_bottle
    return false if bottle.nil?

    unless bottle.compatible_locations?
      warn_about_bottle_locations(bottle, output_warning:)
      return false
    end

    true
  end

  sig { params(dep: Formula, build: BuildOptions).returns(T::Boolean) }
  def install_bottle_for?(dep, build)
    return pour_bottle? if dep == formula

    (
      @build_from_source_formulae.exclude?(dep.full_name) &&
        dep.bottle.present? &&
        dep.pour_bottle? &&
        build.used_options.empty? &&
        dep.bottle&.compatible_locations?
    ) || false
  end

  sig { params(metadata_only: T::Boolean).void }
  def prelude_fetch(metadata_only: false)
    unless @ran_prelude_fetch_metadata
      deprecate_disable_type = DeprecateDisable.type(formula)
      case deprecate_disable_type
      when :deprecated, :disabled
        message = "#{formula.full_name} has been #{DeprecateDisable.message(formula)}"

        if deprecate_disable_type == :disabled && !force?
          GitHub::Actions.puts_annotation_if_env_set!(:error, message)
          raise CannotInstallFormulaError, message
        end

        opoo message
      end

      # Run the formula-self forbidden checks before any source or bottle
      # download is enqueued so a forbidden formula never triggers a fetch.
      forbidden_tap_check(formula_only: true)
      forbidden_formula_check(formula_only: true)

      # Needs to be done before expand_dependencies for compute_dependencies
      fetch_bottle_tab(enqueue: true) if pour_bottle?

      fetch_fetch_deps unless ignore_deps?

      @ran_prelude_fetch_metadata = true
    end

    return if metadata_only || @ran_prelude_fetch

    if pour_bottle?
      @enqueued_bottle_download = enqueue_bottle_download(stage: true)
    elsif formula.loaded_from_api?
      Homebrew::API::Formula.source_download(formula, download_queue:, enqueue: true)
    end

    @ran_prelude_fetch = true
  end

  sig { void }
  def prelude
    prelude_fetch unless @ran_prelude_fetch

    determine_bottle_tab_attributes

    verify_deps_exist unless ignore_deps?

    forbidden_license_check
    forbidden_tap_check
    forbidden_formula_check

    check_install_sanity

    install_fetch_deps if !ignore_deps? && Homebrew::EnvConfig.download_concurrency <= 1
    @ran_prelude = true
  end

  sig { void }
  def determine_bottle_tab_attributes
    Tab.clear_cache

    # Setup bottle_tab_runtime_dependencies for compute_dependencies and
    # bottle_built_os_version for dependency resolution.
    begin
      bottle = selected_bottle
      bottle_tab_attributes = bottle&.tab_attributes || {}
      raw_deps = bottle_tab_attributes.fetch("runtime_dependencies", []).then { |deps| deps || [] }
      bottle_tab_runtime_dependencies = raw_deps.to_h { |dep| [dep["full_name"], dep] }.freeze
      @compute_dependencies = nil if bottle_tab_runtime_dependencies != @bottle_tab_runtime_dependencies
      @bottle_tab_runtime_dependencies = bottle_tab_runtime_dependencies

      if bottle && bottle.tag.system != :all
        # Extract the OS version the bottle was built on.
        # This ensures that when installing older bottles (e.g. Sonoma bottle on Sequoia),
        # we resolve dependencies according to the bottle's built OS, not the current OS.
        @bottle_built_os_version = bottle_tab_attributes.dig("built_on", "os_version")
      end
    rescue Resource::BottleManifest::Error
      # If we can't get the bottle manifest, assume a full dependencies install.
    end
  end

  sig { void }
  def verify_deps_exist
    compute_dependencies
  rescue FormulaUnavailableError => e
    e.dependent = formula.full_name
    raise
  end

  sig { void }
  def check_installation_already_attempted
    return unless self.class.attempted.any? { same_formula?(it) }

    raise FormulaInstallationAlreadyAttemptedError, formula
  end

  sig { void }
  def check_install_sanity
    check_installation_already_attempted

    check_bottle_availability

    return if ignore_deps?

    check_cyclic_dependencies if Homebrew::EnvConfig.developer?

    recursive_deps = if pour_bottle?
      # Include implicit dependencies (except duplicates) in formulae to check
      (formula.runtime_dependencies(read_from_tab: false, undeclared: false) + formula.deps.select(&:implicit?))
        .uniq(&:name)
    else
      formula.recursive_dependencies
    end

    invalid_arch_dependencies = []
    pinned_unsatisfied_deps = []
    recursive_deps.each do |dep|
      dependency = dep.to_formula
      tab = Tab.for_formula(dependency)
      if tab.arch.present? && tab.arch.to_s != Hardware::CPU.arch.to_s
        invalid_arch_dependencies << "#{dep} was built for #{tab.arch}"
      end

      next unless dependency.pinned?
      next if dep.satisfied?
      next if expand_dependencies.none? { |planned_dep| planned_dep.name == dep.name }

      pinned_unsatisfied_deps << dep
    end

    if invalid_arch_dependencies.present?
      raise CannotInstallFormulaError, <<~EOS
        #{formula.full_name} dependencies not built for the #{Hardware::CPU.arch} CPU architecture:
          #{invalid_arch_dependencies.join("\n  ")}
      EOS
    end

    check_pinned_dependencies(pinned_unsatisfied_deps)
  end

  sig { params(deps: T::Array[Dependency]).void }
  def check_pinned_dependencies(deps)
    pinned_deps = deps.select { |dep| dep.to_formula.pinned? }
    return if pinned_deps.empty?

    raise CannotInstallFormulaError,
          "You must `brew unpin #{pinned_deps.join(" ")}` as installing " \
          "#{formula.full_name} requires the latest version of pinned dependencies."
  end

  sig { params(_formula: Formula).returns(T::Boolean) }
  def fresh_install?(_formula) = false

  sig { void }
  def fetch_fetch_deps
    return if @compute_dependencies.blank?

    compute_dependencies(use_cache: false) if @compute_dependencies.any? do |dep|
      next false unless dep.implicit?

      fetch_dependencies
      true
    end
  end

  sig { void }
  def install_fetch_deps
    return if @compute_dependencies.blank?

    compute_dependencies(use_cache: false) if @compute_dependencies.any? do |dep|
      next false unless dep.implicit?

      fetch_dependencies
      install_dependency(dep, report_analytics: true)
      true
    end
  end

  sig { void }
  def build_bottle_preinstall
    @etc_var_preinstall = Find.find(*ETC_VAR_DIRS.select(&:directory?)).to_a
  end

  sig { void }
  def build_bottle_postinstall
    etc_var_postinstall = Find.find(*ETC_VAR_DIRS.select(&:directory?)).to_a
    (etc_var_postinstall - @etc_var_preinstall).each do |file|
      # Keep new `etc`/`var` files in `.bottle` so `Formula#install_etc_var`
      # can restore them later with `InstallRenamed` config handling.
      cp_path_sub(Pathname.new(file), HOMEBREW_PREFIX, formula.bottle_prefix)
    end
  end

  sig { void }
  def install
    lock

    start_time = Time.now
    unless pour_bottle?
      require "install"
      Homebrew::Install.perform_build_from_source_checks
    end

    warn_if_newer_version_available

    check_conflicts

    raise UnbottledError, [formula] if !pour_bottle? && !DevelopmentTools.installed?

    install_required_dependencies

    return if only_deps?

    formula.deprecated_flags.each do |deprecated_option|
      old_flag = deprecated_option.old_flag
      new_flag = deprecated_option.current_flag
      opoo "#{formula.full_name}: #{old_flag} was deprecated; using #{new_flag} instead."
    end

    options = display_options(formula).join(" ")
    oh1 "Installing #{Formatter.identifier(formula.full_name)} #{options}".strip if show_header?

    self.class.attempted << formula

    if pour_bottle?
      begin
        pour
      # Catch any other types of exceptions as they leave us with nothing installed.
      rescue Exception # rubocop:disable Lint/RescueException
        Keg.new(formula.prefix).ignore_interrupts_and_uninstall! if formula.prefix.exist?
        raise
      else
        @poured_bottle = true
      end
    end

    puts_requirement_messages

    build_bottle_preinstall if build_bottle?

    install_from_source unless @poured_bottle

    build_bottle_postinstall if build_bottle?

    opoo "Nothing was installed to #{formula.prefix}" unless formula.latest_version_installed?
    end_time = Time.now
    Homebrew.messages.package_installed(formula.name, end_time - start_time)
  # Always release locks for interrupts and exits too.
  rescue Exception # rubocop:disable Lint/RescueException
    unlock
    raise
  end

  sig { void }
  def check_conflicts
    return if force?
    return if skip_link?
    return unless link_keg

    conflicts = formula.conflicts.select do |c|
      next false if c.name == formula.name || c.name == formula.full_name

      f = Formulary.factory(c.name)
    rescue Homebrew::UntrustedTapError
      name = Formulary.loader_for(c.name, warn: false).name
      (HOMEBREW_LINKED_KEGS/name).exist? && (HOMEBREW_PREFIX/"opt"/name).exist?
    rescue TapFormulaUnavailableError
      # If the formula name is a fully-qualified name let's silently
      # ignore it as we don't care about things used in taps that aren't
      # currently tapped.
      false
    rescue FormulaUnavailableError => e
      # If the formula name doesn't exist any more then complain but don't
      # stop installation from continuing.
      opoo <<~EOS
        #{formula}: #{e.message}
        'conflicts_with "#{c.name}"' should be removed from #{formula.path.basename}.
      EOS

      raise if Homebrew::EnvConfig.developer?

      if (message = issue_reporting_message(formula.tap, formula:, build_options: build_options_for_reporting))
        $stderr.puts message
      end
      false
    else
      f.linked_keg.exist? && f.opt_prefix.exist?
    end

    raise FormulaConflictError.new(formula, conflicts) unless conflicts.empty?
  end

  # Compute and collect the dependencies needed by the formula currently
  # being installed.
  sig { params(use_cache: T::Boolean).returns(T::Array[Dependency]) }
  def compute_dependencies(use_cache: true)
    @compute_dependencies = T.let(nil, T.nilable(T::Array[Dependency])) unless use_cache
    @compute_dependencies ||= begin
      # Needs to be done before expand_dependencies
      fetch_bottle_tab if pour_bottle?

      check_requirements(expand_requirements)
      expand_dependencies
    end
  end

  sig { params(deps: T::Array[Dependency]).returns(T::Array[Formula]) }
  def unbottled_dependencies(deps)
    deps.map(&:to_formula).reject do |dep_f|
      next false unless dep_f.pour_bottle?

      dep_f.bottled?
    end
  end

  sig { params(req_map: T::Hash[Formula, T::Array[Requirement]]).void }
  def check_requirements(req_map)
    @requirement_messages = []
    fatals = []

    req_map.each_pair do |dependent, reqs|
      reqs.each do |req|
        next if dependent.latest_version_installed? && req.is_a?(MacOSRequirement) && req.comparator == "<="

        @requirement_messages << "#{dependent}: #{req.message}"
        fatals << req if req.fatal?
      end
    end

    return if fatals.empty?

    puts_requirement_messages
    raise UnsatisfiedRequirements, fatals
  end

  sig { params(formula: Formula).returns(T::Array[Requirement]) }
  def runtime_requirements(formula)
    runtime_deps = formula.runtime_formula_dependencies(undeclared: false)
    recursive_requirements = formula.recursive_requirements do |dependent, _|
      next Dependable::PRUNE unless runtime_deps.include?(dependent)
    end
    (recursive_requirements.to_a + formula.requirements.to_a).reject(&:build?).uniq
  end

  sig { returns(T::Hash[Formula, T::Array[Requirement]]) }
  def expand_requirements
    unsatisfied_reqs = Hash.new { |h, k| h[k] = [] }
    formulae = [formula]
    formula_deps_map = formula.recursive_dependencies
                              .to_h { |dep| [dep.name, dep] }

    while (f = formulae.pop)
      runtime_requirements = runtime_requirements(f)
      f.recursive_requirements do |dependent, req|
        dependent = T.cast(dependent, Formula)
        build = effective_build_options_for(dependent)
        install_bottle_for_dependent = install_bottle_for?(dependent, build)

        keep_build_test = runtime_requirements.include?(req)
        keep_build_test ||= req.test? && include_test? && dependent == f
        keep_build_test ||= req.build? && !install_bottle_for_dependent && !dependent.latest_version_installed?

        if prune_requirement?(req, build, keep_build_test:) ||
           formula_deps_map[dependent.name]&.build? ||
           (only_deps? && f == dependent)
          next Dependable::PRUNE
        end

        unsatisfied_reqs[dependent] << req
        nil # Return nil to satisfy T.nilable(Symbol) block sig (Array from << would violate it).
      end
    end

    unsatisfied_reqs
  end

  sig {
    params(
      formula:                 Formula,
      unkeepable_dependencies: T::Array[String],
      kept_dependencies:       T::Hash[Formula, T::Array[String]],
    ).returns(T::Array[Dependency])
  }
  def expand_dependencies_for_formula_once(formula, unkeepable_dependencies, kept_dependencies)
    # Cache for this expansion only. FormulaInstaller has a lot of inputs which can alter expansion.
    cache_key = "FormulaInstaller-#{formula.full_name}-#{Time.now.to_f}"
    formula_cache = T.let({}, T::Hash[Dependency, Formula])
    satisfied_cache = T.let(
      {},
      T::Hash[T::Array[T.nilable(T.any(Dependency, String, Integer))], T::Boolean],
    )
    Dependency.expand(formula, cache_key:, formula_cache:) do |dependent, dep|
      dependent = T.cast(dependent, Formula)
      build = effective_build_options_for(dependent)

      minimum_version = @bottle_tab_runtime_dependencies.dig(dep.name, "version").presence
      minimum_version = Version.new(minimum_version) if minimum_version
      minimum_revision = @bottle_tab_runtime_dependencies.dig(dep.name, "revision")&.to_i
      bottle_os_version = @bottle_built_os_version

      next Dependable::PRUNE if dep.prune_from_option?(build)
      next Dependable::PRUNE if prune_build_or_test_dependency?(formula, dependent, dep, build)

      satisfied_cache_key = T.let([
        dep,
        minimum_version&.to_s,
        minimum_revision,
        bottle_os_version,
      ], T::Array[T.nilable(T.any(Dependency, String, Integer))])
      satisfied = satisfied_cache.fetch(satisfied_cache_key) do
        satisfied_cache[satisfied_cache_key] = dep.satisfied?(minimum_version:, minimum_revision:, bottle_os_version:)
      end

      next Dependable::SKIP if satisfied
      next if build_bottle? || (!dep.build? && install_bottle_for?(dependent, build))

      dep_formula = dep.to_formula
      next if unkeepable_dependencies.include?(dep_formula.full_name)
      next unless dep.satisfied?(minimum_compatibility_version: dep_formula.compatibility_version)

      runtime_names = installed_runtime_dependencies(dep, dep_formula)
      next unless runtime_names

      # Keep the installed dependency as-is, including the dependencies it was built against.
      kept_dependencies[dep_formula] = runtime_names
      Dependable::PRUNE
    end
  end

  sig { params(formula: Formula).returns(T::Array[Dependency]) }
  def expand_dependencies_for_formula(formula)
    unkeepable_dependencies = []
    kept_dependencies = T.let({}, T::Hash[Formula, T::Array[String]])
    deps = expand_dependencies_for_formula_once(formula, unkeepable_dependencies, kept_dependencies)
    return deps if kept_dependencies.empty?

    reachable_dependencies = formula.recursive_dependencies do |dependent, dep|
      Dependable::PRUNE if dep.prune_from_option?(effective_build_options_for(T.cast(dependent, Formula)))
    end

    # Each pass rules out at least one more dependency, so at worst this ends with none kept.
    reachable_dependencies.size.times do
      incompatible_upgrades = deps.filter_map do |dep|
        dep_formula = dep.to_formula
        next if dep.installed?(minimum_compatibility_version: dep_formula.compatibility_version)

        # Poured kegs never record a `compatibility_version`, so an empty receipt isn't
        # a known incompatibility. An `:all` bottle has no compiled code to link against
        # and a keg without headers has nothing to compile against.
        next if dep_formula.bottle_tag?(:all) &&
                !dep_formula.any_installed_keg&.join("include")&.exist? &&
                Tab.for_formula(dep_formula).source.dig("versions", "compatibility_version").nil?

        dep_formula.full_name
      end << formula.full_name
      newly_unkeepable_dependencies = kept_dependencies.filter_map do |kept, runtime_dependency_names|
        kept.full_name if runtime_dependency_names.intersect?(incompatible_upgrades)
      end
      return deps if newly_unkeepable_dependencies.empty?

      unkeepable_dependencies.concat(newly_unkeepable_dependencies)
      kept_dependencies = {}
      deps = expand_dependencies_for_formula_once(formula, unkeepable_dependencies, kept_dependencies)
    end
    deps
  end

  sig { returns(T::Array[Dependency]) }
  def expand_dependencies = expand_dependencies_for_formula(formula)

  sig { params(dependent: Formula).returns(BuildOptions) }
  def effective_build_options_for(dependent)
    args  = dependent.build.used_options
    args |= options if dependent == formula
    args |= Tab.for_formula(dependent).used_options
    args &= dependent.options
    BuildOptions.new(args, dependent.options)
  end

  sig { params(formula: Formula).returns(T::Array[String]) }
  def display_options(formula)
    options = if formula.head?
      ["--HEAD"]
    else
      []
    end
    options += effective_build_options_for(formula).used_options.to_a.map(&:to_s)
    options
  end

  sig { params(deps: T::Array[Dependency]).void }
  def install_dependencies(deps)
    check_pinned_dependencies(deps)

    if deps.empty? && only_deps?
      puts "All dependencies for #{formula.full_name} are satisfied."
    elsif !deps.empty?
      deps_with_formulae = deps.map { |dep| [dep, dep.to_formula] }
      if deps.length > 1
        names = deps_with_formulae.map do |dep, dep_formula|
          installed = dep_formula.any_version_installed?
          pretty_install_status(Formatter.identifier(dep), installed:,
                                outdated: installed && dep_formula.outdated?, mark_uninstalled: false,
                                bold: false)
        end
        oh1 "Installing dependencies for #{formula.full_name}:#{Tty.reset} #{Utils::Text.to_sentence(names)}",
            truncate: false
      end
      deps_with_formulae.each { |dep, dep_formula| install_dependency(dep, dep_formula) }
    end

    @show_header = true unless deps.empty?
  end

  sig { params(dep: Dependency).void }
  def fetch_dependency(dep)
    df = dep.to_formula
    fi = FormulaInstaller.new(
      df,
      force_bottle:               false,
      # When fetching we don't need to recurse the dependency tree as it's already
      # been done for us in `compute_dependencies` and there's no requirement to
      # fetch in a particular order.
      # Note, this tree can vary when pouring bottles so we need to check it then.
      ignore_deps:                !pour_bottle?,
      include_test_formulae:      @include_test_formulae,
      build_from_source_formulae: @build_from_source_formulae,
      keep_tmp:                   keep_tmp?,
      debug_symbols:              debug_symbols?,
      force:                      force?,
      debug:                      debug?,
      quiet:                      quiet?,
      verbose:                    verbose?,
    )
    fi.download_queue = download_queue
    fi.prelude
    fi.enqueue_fetch
  end

  # Dependencies still needed after fetching, with the options used to install them.
  sig { returns(T::Array[FormulaInstaller]) }
  def verified_dependency_installers
    return [] if ignore_deps?

    compute_dependencies(use_cache: false).filter_map do |dep|
      installer, = prepare_dependency(dep, dep.to_formula)
      installer if verified_dependency?(installer)
    rescue
      # Installation will report an unreadable receipt or unavailable download.
      nil
    end
  rescue
    []
  end

  sig { params(installer: FormulaInstaller).returns(T::Boolean) }
  def verified_dependency?(installer)
    download_queue.downloaded_and_verified?(installer.downloadable)
  rescue
    false
  end

  # Read the dependency's receipt before installation unlinks or moves its keg.
  sig { params(dep: Dependency, dep_formula: Formula).returns([FormulaInstaller, T.nilable(Keg), T.nilable(Tab)]) }
  def prepare_dependency(dep, dep_formula)
    linked_keg = Keg.new(resolved_path(dep_formula.linked_keg)) if dep_formula.linked_keg.directory?
    tab = linked_keg&.tab
    tab ||= Keg.new(dep_formula.prefix).tab if dep_formula.latest_version_installed?

    options = Options.new
    options |= tab.used_options if tab.present?
    options |= Tab.remap_deprecated_options(dep_formula.deprecated_options, dep.options)
    options &= dep_formula.options

    link_keg = if linked_keg&.linked?
      true
    elsif dep_formula.any_version_installed?
      false
    end

    fi = FormulaInstaller.new(
      dep_formula,
      options:,
      link_keg:,
      # Keg-only and unlinked formulae have no linked keg, so fall back to the receipt an upgrade would read.
      installed_on_request:       dep_formula.any_version_installed? &&
                                  (tab || Tab.for_formula(dep_formula)).installed_on_request,
      force_bottle:               false,
      include_test_formulae:      @include_test_formulae,
      build_from_source_formulae: @build_from_source_formulae,
      keep_tmp:                   keep_tmp?,
      debug_symbols:              debug_symbols?,
      force:                      force?,
      debug:                      debug?,
      quiet:                      quiet?,
      verbose:                    verbose?,
    )
    [fi, linked_keg, tab]
  end

  sig { params(dep: Dependency, dep_formula: Formula, report_analytics: T::Boolean).void }
  def install_dependency(dep, dep_formula = dep.to_formula, report_analytics: false)
    upgrading = dep_formula.outdated?
    if upgrading && dep_formula.optlinked?
      installed_version = Keg.new(dep_formula.opt_prefix).version
      upgrade_from = "#{installed_version} -> "
    end

    fi, linked_keg, tab = prepare_dependency(dep, dep_formula)
    keg_was_linked = linked_keg&.linked?
    linked_keg&.unlink

    if dep_formula.latest_version_installed?
      installed_keg = Keg.new(dep_formula.prefix)
      tmp_keg = Pathname.new("#{installed_keg}.tmp")
      installed_keg.rename(tmp_keg) unless tmp_keg.directory?
    end

    check_dependency_tap(dep_formula, tab)

    action = upgrading ? "Upgrading" : "Installing"
    oh1 "#{action} #{formula.full_name} dependency: #{Formatter.identifier(dep.name)} " \
        "(#{upgrade_from}#{dep_formula.pkg_version})"
    run_dependency_installer(fi, report_analytics:)
  # Handle all possible exceptions installing deps.
  rescue Exception => e # rubocop:disable Lint/RescueException
    Utils::Interrupts.ignore do
      tmp_keg.rename(installed_keg.to_path) if tmp_keg && !installed_keg.directory?
      linked_keg.link(verbose: verbose?) if keg_was_linked
    end
    raise unless e.is_a? FormulaInstallationAlreadyAttemptedError

    # We already attempted to install f as part of another formula's
    # dependency tree. In that case, don't generate an error, just move on.
    nil
  else
    Utils::Interrupts.ignore { FileUtils.rm_r(tmp_keg) if tmp_keg&.directory? }
    fi.raise_deferred_signal
  end

  sig { void }
  def caveats
    return if only_deps?

    audit_installed if Homebrew::EnvConfig.developer?

    return unless installed_on_request?
    return if quiet?

    caveats = Caveats.new(formula)
    return if caveats.empty?

    Homebrew.messages.record_completions_and_elisp(caveats.completions_and_elisp)
    return if caveats.caveats.empty?

    Homebrew.messages.record_caveats(formula.name, caveats)
  end

  sig { returns(T.nilable(String)) }
  def link_manual_command_warning
    return unless installed_on_request?
    return unless formula.keg_only?
    return unless formula.keg_only_reason&.versioned_formula?
    return if link_keg
    return if formula.linked?

    reason = formula.link_overwrite_reason
    return if reason.blank?

    <<~EOS
      #{formula.full_name} was installed but not linked because #{reason}.
      To link this version, run:
        brew link #{formula.full_name}
    EOS
  end

  # Callers that roll back on errors must defer the signal until their backup is gone.
  sig { params(defer_signal: T::Boolean).void }
  def finish(defer_signal: false)
    return if only_deps?

    ohai "Finishing up" if verbose?

    keg = Keg.new(formula.prefix)
    link(keg)
    warning = link_manual_command_warning
    opoo warning if !quiet? && warning.present?

    install_service

    fix_dynamic_linkage(keg) if @fix_linkage_on_finish

    require "install"
    Homebrew::Install.global_post_install

    if build_bottle? || skip_post_install?
      report_skipped_post_install unless quiet?
    else
      install_etc_var_and_run_post_install
    end

    keg.prepare_debug_symbols if debug_symbols?

    # Updates the cache for a particular formula after doing an install
    CacheStoreDatabase.use(:linkage) do |db|
      break unless db.created?

      typed_db = T.cast(db, CacheStoreDatabase[String, T::Hash[String, T.anything]])
      LinkageChecker.new(keg, formula, cache_db: typed_db, rebuild_cache: true)
    end

    update_install_metadata(keg)
    update_build_environment

    caveats

    ohai "Summary" if verbose? || show_summary_heading?
    puts summary

    self.class.installed << formula
    raise_deferred_signal unless defer_signal
  ensure
    unlock
  end

  sig { returns(String) }
  def summary
    s = +""
    s << "#{Homebrew::EnvConfig.install_badge}  " unless Homebrew::EnvConfig.no_emoji?
    s << "#{resolved_path(formula.prefix)}: #{formula.prefix.abv}"
    s << ", built in #{pretty_duration build_time}" if build_time
    s.freeze
  end

  sig { returns(T.nilable(Float)) }
  def build_time
    return if !@start_time || interactive?
    return @build_time if @build_time

    elapsed = Time.now - @start_time
    @build_time = T.let(elapsed, T.nilable(Float))
  end

  sig { returns(T::Array[String]) }
  def sanitized_argv_options
    args = []
    args << "--ignore-dependencies" if ignore_deps?

    if build_bottle?
      args << "--build-bottle"
      args << "--bottle-arch=#{@bottle_arch}" if @bottle_arch
    end

    args << "--git" if git?
    args << "--interactive" if interactive?
    args << "--verbose" if verbose?
    args << "--debug" if debug?
    args << "--cc=#{@cc}" if @cc
    args << "--keep-tmp" if keep_tmp?

    if debug_symbols?
      args << "--debug-symbols"
      args << "--build-from-source"
    end

    append_environment_args(args)

    args << "--HEAD" if formula.head?

    args
  end

  sig { returns(T::Array[String]) }
  def build_argv = sanitized_argv_options + options.as_flags

  sig { returns(T::Array[String]) }
  def build_options_for_reporting
    flags = build_argv
    # gist-logs may run with a different developer setting from the build.
    flags << "HOMEBREW_DEVELOPER=1" if build_bottle? && Homebrew::EnvConfig.developer?
    if build_from_source?
      flags | ["--build-from-source"]
    else
      flags
    end
  end

  sig { void }
  def build
    retain_tmp = retain_build_tmp?
    FileUtils.rm_rf(formula.logs)

    @start_time = Time.now

    # If the formula is still loaded from the API (i.e. the source .rb was never
    # fetched), attempt to download the source now. Without this, specified_path
    # would point at a JSON file (e.g. formula.jws.json) which build.rb cannot
    # load. See: https://github.com/orgs/Homebrew/discussions/6455
    @formula = Homebrew::API::Formula.source_download_formula(formula) if formula.loaded_from_api?

    logged_options = build_options_for_reporting
    formula.logs.mkpath
    formula.build_options_log.write([formula.full_name, *logged_options].join(" "))

    staging_path = (create_staging_path if formula.fetch_defined?)
    run_fetch(staging_path:) if staging_path

    # 1. formulae can modify ENV, so we must ensure that each
    #    installation has a pristine ENV when it starts, forking now is
    #    the easiest way to do this
    build_in_sandbox(staging_path, retain_tmp:)

    formula.update_head_version

    raise "Empty installation" if !formula.prefix.directory? || Keg.new(formula.prefix).empty_installation?
  # Handle all possible exceptions when building.
  rescue Exception => e # rubocop:disable Lint/RescueException
    if e.is_a? BuildError
      e.formula = formula
      e.options = display_options(formula)
      e.build_flags = logged_options if logged_options
    end

    Utils::Interrupts.ignore do
      # any exceptions must leave us with nothing installed
      formula.update_head_version
      FileUtils.rm_r(formula.prefix) if formula.prefix.directory?
      rmdir_if_possible(formula.rack)
    end
    raise e
  ensure
    # The build child removes the shared staging directory unless it has to
    # be kept, so this only matters when no child got as far as staging.
    FileUtils.rm_rf(staging_path) if staging_path && !retain_tmp && !debug?
  end

  # Runs the formula's `fetch` method with network access before `install`
  # builds from source; `brew fetch --build-from-source` also runs it.
  sig { params(staging_path: T.nilable(Pathname)).void }
  def run_fetch(staging_path: nil)
    @formula = Homebrew::API::Formula.source_download_formula(formula) if formula.loaded_from_api?

    retain_tmp = retain_build_tmp?
    with_env(HOMEBREW_BUILD_FETCH_PHASE: "1", HOMEBREW_BUILD_STAGING_PATH: staging_path) do
      Sandbox.run_or_fork(*build_args(formula_path), step: "fetching", retain_tmp:, debug: debug?) do |sandbox|
        add_build_sandbox_rules(sandbox, formula_path)
        sandbox.deny_read_home
        sandbox.allow_write_temp_and_cache
        sandbox.allow_write_path(staging_path) if staging_path
        sandbox.protect_homebrew_state
      end
    end
  end

  sig { returns(Pathname) }
  def formula_path
    formula_path = formula.specified_path
    raise ArgumentError, "#{formula.full_name} has no formula path" if formula_path.nil?

    formula_path
  end

  sig { params(formula_path: Pathname).returns(T::Array[T.any(String, Pathname)]) }
  def build_args(formula_path)
    ["nice", *Sandbox.ruby_command("build.rb", formula_path, *build_argv)]
  end

  sig { params(sandbox: Sandbox, formula_path: Pathname).void }
  def add_build_sandbox_rules(sandbox, formula_path)
    sandbox.allow_read_if_exists path: formula_path
    require "trust"
    sandbox.allow_read_if_exists path: Homebrew::Trust.trust_file
    formula.logs.mkpath
    sandbox.allow_write_log(formula)
    sandbox.allow_cvs
    sandbox.allow_fossil
  end

  # The fetch and build phases run in separate sandboxes, so unpack the source
  # once into a directory that outlives both.
  sig { returns(Pathname) }
  def create_staging_path
    staging = Mktemp.new(formula.name, retain: true, retain_in_cache: debug_symbols?)
    staging.quiet!
    staging_path = staging.run(chdir: false, &:tmpdir)
    raise "Failed to create a staging directory for #{formula.name}" if staging_path.nil?

    staging_path
  end

  sig { params(keg: Keg).void }
  def link(keg)
    Formula.clear_cache

    if skip_link? && !quiet?
      ohai "Skipping 'link' on request"
      puts "You can run it manually using:"
      puts "  brew link #{formula.full_name}"
    end

    if !link_keg || skip_link?
      begin
        keg.optlink(verbose: verbose?, overwrite: overwrite?)
      rescue Keg::LinkError => e
        ofail "Failed to create #{formula.opt_prefix}"
        puts "Builds that depend on #{formula.full_name} may fail."
        puts e
      end
      return
    end

    if keg.linked?
      opoo "This keg was marked linked already, continuing anyway"
      keg.remove_linked_keg_record
    end

    pinned_siblings = formula.link_overwrite_formulae.select { |sibling| sibling.pinned? && sibling.linked? }
    Homebrew::Unlink.unlink_link_overwrite_formulae(formula, locked_formulae: self.class.locked, verbose: verbose?)

    link_overwrite_backup = {} # Hash: conflict file -> backup file
    backup_dir = HOMEBREW_CACHE/"Backup"

    begin
      keg.link(verbose: verbose?, overwrite: overwrite?)
    rescue Keg::ConflictError => e
      conflict_file = e.dst
      if formula.link_overwrite?(conflict_file) && !link_overwrite_backup.key?(conflict_file)
        backup_file = backup_dir/conflict_file.relative_path_from(HOMEBREW_PREFIX).to_s
        backup_file.parent.mkpath
        FileUtils.mv conflict_file, backup_file
        link_overwrite_backup[conflict_file] = backup_file
        retry
      end
      ofail "Could not link #{formula.full_name} into #{HOMEBREW_PREFIX}."
      puts e
      puts
      puts "Possible conflicting files are:"
      keg.link(dry_run: true, overwrite: true, verbose: verbose?)
      @show_summary_heading = true
    rescue Keg::LinkError => e
      ofail "Could not link #{formula.full_name} into #{HOMEBREW_PREFIX}."
      puts e
      puts
      puts "You can try again using:"
      puts "  brew link #{formula.name}"
      @show_summary_heading = true
    # Handle all other possible exceptions when linking.
    rescue Exception => e # rubocop:disable Lint/RescueException
      ofail "An unexpected error prevented linking #{formula.full_name} into #{HOMEBREW_PREFIX}."
      puts e

      if debug?
        require "utils/backtrace"
        puts Utils::Backtrace.clean(e)
      end

      @show_summary_heading = true
      Utils::Interrupts.ignore do
        keg.unlink
        link_overwrite_backup.each do |origin, backup|
          origin.parent.mkpath
          FileUtils.mv backup, origin
        end
      end
      raise
    end

    warn_about_pinned_siblings(pinned_siblings)

    return if link_overwrite_backup.empty?

    opoo "These files were overwritten during the `brew link` step:"
    puts link_overwrite_backup.keys
    puts
    puts "They have been backed up to: #{backup_dir}"
    @show_summary_heading = true
  end

  sig { void }
  def install_service
    service = if formula.service? && formula.service.command?
      service_path = formula.systemd_service_path
      service_path.atomic_write(formula.service.to_systemd_unit)
      service_path.chmod 0644

      if formula.service.timed?
        timer_path = formula.systemd_timer_path
        timer_path.atomic_write(formula.service.to_systemd_timer)
        timer_path.chmod 0644
      end

      formula.service.to_plist
    end
    return unless service

    launchd_service_path = formula.launchd_service_path
    launchd_service_path.atomic_write(service)
    launchd_service_path.chmod 0644
    log = formula.var/"log"
    log.mkpath if service.include? log.to_s
  # Handle all possible exceptions when installing service files.
  rescue Exception => e # rubocop:disable Lint/RescueException
    puts e
    ofail "Failed to install service files"

    require "utils/backtrace"
    odebug e, Utils::Backtrace.clean(e)
  end

  # Whether {#fix_dynamic_linkage} has anything to do for the keg.
  sig { params(_keg: Keg).returns(T::Boolean) }
  def fix_dynamic_linkage?(_keg) = true

  sig { params(keg: Keg).void }
  def fix_dynamic_linkage(keg)
    return unless fix_dynamic_linkage?(keg)

    if Sandbox.isolate_operation?
      keg.require_relocation! if JSON.parse(Sandbox.operation("fix_linkage", JSON.generate(path: keg.to_s),
                                                              write_paths: [Pathname(keg.to_s)]))
    else
      keg.fix_dynamic_linkage
    end
  # Rescue all possible exceptions when fixing linkage.
  rescue Exception => e # rubocop:disable Lint/RescueException
    report_linkage_failure(e.message)

    require "utils/backtrace"
    odebug "Backtrace", Utils::Backtrace.clean(e)
  end

  sig { void }
  def clean
    ohai "Cleaning" if verbose?
    Cleaner.new(formula).clean
  # Handle all possible exceptions when cleaning does not complete.
  rescue Exception => e # rubocop:disable Lint/RescueException
    opoo "The cleaning step did not complete successfully"
    puts "Installation succeeded. Linking #{formula.full_name} into your prefix."

    require "utils/backtrace"
    odebug e, Utils::Backtrace.clean(e)

    Homebrew.failed = true
    @show_summary_heading = true
  end

  sig { returns(T.any(String, Pathname)) }
  def post_install_formula_path
    # Use the formula from the keg when any of the following is true:
    # * We're installing from the JSON API and it has a Ruby post-install hook
    # * We're installing a local bottle file
    # * We're building from source
    # * The formula doesn't exist in the tap (or the tap isn't installed)
    # * The installed keg has a different version from the selected formula.
    #
    # Otherwise use the selected tap formula, without evaluating the keg's
    # recipe while choosing the path.
    tap_formula_path = formula_path
    installed_prefix = formula.any_installed_prefix
    return tap_formula_path if installed_prefix.nil?

    keg_formula_path = Formulary.keg_formula_path(installed_prefix, formula.name)
    if formula.loaded_from_api?
      return formula.full_name unless formula.post_install_defined?

      # odeprecated "loading `post_install` from an installed Ruby formula", "`post_install_steps`"

      return keg_formula_path
    end
    return keg_formula_path if formula.local_bottle_path
    return keg_formula_path if build_from_source?

    return keg_formula_path unless tap_formula_path.exist?

    return keg_formula_path if Keg.new(installed_prefix).version != formula.pkg_version

    tap_formula_path
  end

  sig { void }
  def post_install
    source = post_install_formula_path
    source_args = [source]
    source_args << "--formula-name" if source.is_a?(String)
    Sandbox.with_preserved_brew_file do
      Sandbox.run_or_fork("nice", *Sandbox.ruby_command("postinstall.rb", *source_args),
                          step: "running post-install", debug: debug?) do |sandbox|
        formula.logs.mkpath
        sandbox.allow_write_log(formula)
        sandbox.allow_write_xcode
        sandbox.allow_write_cellar(formula)
        sandbox.add_install_hook_rules(
          network_access_allowed: formula.network_access_allowed?(:postinstall),
        )
        Keg.keg_link_directories.each do |dir|
          sandbox.allow_write_path "#{HOMEBREW_PREFIX}/#{dir}"
        end
        # Created ahead of the sandbox so the Linux backend does not record it
        # as its own and remove it when it is still empty at cleanup.
        libexec = HOMEBREW_PREFIX/"libexec"
        libexec.mkpath if HOMEBREW_PREFIX.writable?
        sandbox.allow_write_path libexec if libexec.directory?
        sandbox.protect_homebrew_state
      end
    end
  # Handle all possible exceptions when postinstall does not complete.
  rescue Exception => e # rubocop:disable Lint/RescueException
    opoo "The post-install step did not complete successfully"
    puts "You can try again using:"
    puts "  brew postinstall #{formula.full_name}"

    require "utils/backtrace"
    odebug e, Utils::Backtrace.clean(e), always_display: Homebrew::EnvConfig.developer?

    Homebrew.failed = true
    @show_summary_heading = true

    raise if e.is_a?(SignalException)
  end

  # Stop `brew` for a signal received while {#finish} ran the post-install step.
  sig { void }
  def raise_deferred_signal
    raise @deferred_signal if @deferred_signal
  end

  sig { void }
  def fetch_dependencies
    return if ignore_deps?

    # Don't output dependencies if we're explicitly installing them.
    deps = compute_dependencies.reject do |dep|
      self.class.fetched.include?(dep.to_formula)
    end

    return if deps.empty?

    deps.each { fetch_dependency(it) }
  end

  sig { returns(T.nilable(Formula)) }
  def previously_fetched_formula
    self.class.fetched.find { same_formula?(it) }
  end

  sig { params(quiet: T::Boolean, enqueue: T::Boolean, bottle: T.nilable(Bottle)).void }
  def fetch_bottle_tab(quiet: false, enqueue: false, bottle: nil)
    return if @fetch_bottle_tab
    return if formula.local_bottle_path

    bottle ||= selected_bottle
    if bottle && (manifest_resource = bottle.github_packages_manifest_resource)
      if enqueue
        download_queue.enqueue(manifest_resource) unless manifest_resource.downloaded_and_valid?
      else
        begin
          bottle.fetch_tab(quiet:)
        rescue DownloadError, Resource::BottleManifest::Error
          # do nothing
        end
      end
    else
      begin
        formula.fetch_bottle_tab(quiet: quiet)
      rescue DownloadError, Resource::BottleManifest::Error
        # do nothing
      end
    end

    @fetch_bottle_tab = T.let(true, T.nilable(TrueClass))
  end

  sig { void }
  def fetch
    enqueue_fetch
    download_queue.fetch(heading: "Fetching downloads for: #{Formatter.identifier(formula.full_name)}")
  end

  sig { void }
  def enqueue_fetch
    return if previously_fetched_formula

    downloadable_object = T.let(nil, T.nilable(Downloadable))
    check_attestation = T.let(false, T::Boolean)
    local_bottle_path = formula.local_bottle_path
    bottle_install, bottle_download = prepare_bottle_download(local_bottle_path)

    fetch_dependencies

    return if only_deps?
    return if local_bottle_path

    downloadable_object = bottle_download || downloadable
    if bottle_install
      if bottle_download.nil?
        fetch_bottle_tab(enqueue: true)
        check_attestation = verify_bottle_attestation?
      end
    else
      @formula = Homebrew::API::Formula.source_download_formula(formula) if formula.loaded_from_api?

      formula.enqueue_resources_and_patches(download_queue:)

      downloadable_object = downloadable
    end

    # Check attestation after download completes. Skip downloads already
    # enqueued (with staging) by `prelude_fetch` so a completed early fetch is
    # not requeued and reported a second time.
    download_queue.enqueue(downloadable_object, check_attestation:) if @enqueued_bottle_download.nil?

    self.class.fetched << formula
  rescue CannotInstallFormulaError
    if (cached_download = downloadable_object&.cached_download)&.exist?
      cached_download.unlink
    end

    raise
  end

  # Start the formula's own bottle download without waiting for its bottle
  # manifest or dependency resolution; both call sites have already checked
  # `pour_bottle?`.
  sig { params(stage: T::Boolean).returns(T.nilable(Downloadable)) }
  def enqueue_bottle_download(stage:)
    return if only_deps? || formula.local_bottle_path

    bottle_download = downloadable
    download_queue.enqueue(bottle_download, check_attestation: verify_bottle_attestation?, stage:)
    bottle_download
  end

  sig { returns(T::Boolean) }
  def verify_bottle_attestation?
    !Homebrew::EnvConfig.no_verify_attestations? && formula.tap.present?
  end

  sig { returns(Downloadable) }
  def downloadable
    if (bottle_path = formula.local_bottle_path)
      Resource::Local.new(bottle_path.to_s)
    elsif pour_bottle?
      bottle = selected_bottle
      odie "Bottle for #{formula.full_name} is unavailable." if bottle.nil?

      bottle
    else
      resource = formula.resource
      odie "Resource for #{formula.full_name} is unavailable." if resource.nil?

      resource
    end
  end

  sig { returns(T.nilable(Bottle)) }
  def selected_bottle
    @selected_bottle ||= api_bottle || formula.bottle || formula.bottle_for_tag(Utils::Bottles.tag)
  end

  sig { returns(T.nilable(Bottle)) }
  def api_bottle
    return @api_bottle if @api_bottle_loaded

    @api_bottle_loaded = true
    return unless formula.loaded_from_internal_api?
    return unless formula.core_formula?

    @api_bottle = Homebrew::API::FormulaBottle.bottle(
      name:           formula.name,
      formula_struct: Homebrew::API::Internal.formula_struct(formula.name),
      formula:,
    )
  end

  sig { void }
  def pour
    stage_bottle
    tab = write_bottle_receipt
    keg = Keg.new(formula.prefix)
    bottle_specification = T.let(formula.bottle_specification, BottleSpecification)
    skip_linkage = bottle_specification.skip_relocation?(tab:)
    needs_linkage_fix = !skip_linkage
    if Homebrew::EnvConfig.bottle_domain_custom? && tab.changed_files.nil?
      opoo_once <<~EOS
        No bottle relocation metadata was found for this `HOMEBREW_BOTTLE_DOMAIN`.
        Performing full relocation. Ask the mirror operator to provide
        an OCI registry proxy of `ghcr.io` that includes manifests and their
        `sh.brew.tab` annotations, then use `HOMEBREW_ARTIFACT_DOMAIN` instead.
      EOS
      skip_linkage = false
    end

    build_cellar = if tab.built_prefix
      "#{tab.built_prefix}/Cellar"
    else
      Utils::Bottles.tag.default_cellar
    end
    build_prefix = Pathname(build_cellar).parent.to_s
    cellar = bottle_specification.tag_to_cellar
    relocatable = BottleSpecification::RELOCATABLE_CELLARS.include?(cellar)
    relocatable ||= formula.local_bottle_path && tab.bottle_relocatable

    # Share the worker only when no build-prefix rewrites need to run before linkage repair.
    fix_linkage = needs_linkage_fix && build_prefix == HOMEBREW_PREFIX.to_s &&
                  (relocatable || cellar == HOMEBREW_CELLAR.to_s) && Sandbox.isolate_operation?
    @fix_linkage_on_finish = needs_linkage_fix && !fix_linkage
    linkage_error = keg.replace_placeholders_with_locations(tab.changed_files, skip_linkage:,
                                                           linkage_files: tab.linkage_files, fix_linkage:)
    report_linkage_failure(linkage_error) if linkage_error

    # Older bottles may still contain absolute symlinks into their build prefix.
    if build_prefix != HOMEBREW_PREFIX.to_s
      keg.relativize_prefix_symlinks!(prefix: build_prefix,
                                      cellar: build_cellar)
    end

    return if relocatable

    relocate_bottle_prefix(tab, keg, cellar, build_cellar, build_prefix)
  end

  sig { override.params(output: T.nilable(String)).void }
  def problem_if_output(output)
    return unless output

    opoo output
    @show_summary_heading = true
  end

  sig { void }
  def audit_installed
    unless formula.keg_only?
      problem_if_output(check_env_path(formula.bin))
      problem_if_output(check_env_path(formula.sbin))
    end
    super
  end

  sig { returns(T::Array[Formula]) }
  def self.locked
    @locked ||= T.let([], T.nilable(T::Array[Formula]))
  end

  sig { void }
  def forbidden_license_check
    forbidden_licenses = Homebrew::EnvConfig.forbidden_licenses.to_s.dup
    SPDX::ALLOWED_LICENSE_SYMBOLS.each do |s|
      option_name = s.to_s.tr("_", " ")
      pattern = /#{option_name}/i
      forbidden_licenses.sub!(pattern, s.to_s)
    end

    invalid_licenses = []
    forbidden_licenses = forbidden_licenses.split.each_with_object({}) do |license, hash|
      license_sym = license.to_sym
      license = license_sym if SPDX::ALLOWED_LICENSE_SYMBOLS.include?(license_sym)

      unless SPDX.valid_license?(license)
        invalid_licenses << license
        next
      end

      hash[license] = SPDX.license_version_info(license)
    end

    if invalid_licenses.present?
      opoo <<~EOS
        `$HOMEBREW_FORBIDDEN_LICENSES` contains invalid license identifiers: #{Utils::Text.to_sentence(invalid_licenses)}
        These licenses will not be forbidden. See the valid SPDX license identifiers at:
          #{Formatter.url("https://spdx.org/licenses/")}
        And the licenses for a formula with:
          brew info <formula>
      EOS
    end

    return if forbidden_licenses.blank?

    owner = Homebrew::EnvConfig.forbidden_owner
    owner_contact = if (contact = Homebrew::EnvConfig.forbidden_owner_contact.presence)
      "\n#{contact}"
    end

    unless ignore_deps?
      compute_dependencies.each do |dep|
        dep_f = dep.to_formula
        next unless SPDX.licenses_forbid_installation? dep_f.license, forbidden_licenses

        raise CannotInstallFormulaError, <<~EOS
          The installation of #{formula.name} has a dependency on #{dep.name} where all
          its licenses were forbidden by #{owner} in `$HOMEBREW_FORBIDDEN_LICENSES`:
            #{SPDX.license_expression_to_string dep_f.license}#{owner_contact}
        EOS
      end
    end

    return if only_deps?

    return unless SPDX.licenses_forbid_installation? formula.license, forbidden_licenses

    raise CannotInstallFormulaError, <<~EOS
      #{formula.name}'s licenses are all forbidden by #{owner} in `$HOMEBREW_FORBIDDEN_LICENSES`:
        #{SPDX.license_expression_to_string formula.license}#{owner_contact}
    EOS
  end

  sig { params(formula_only: T::Boolean).void }
  def forbidden_tap_check(formula_only: false)
    return if Tap.allowed_taps.blank? && Tap.forbidden_taps.blank?

    # Check the formula itself before its dependencies, since dependency
    # resolution can trigger downloads via `compute_dependencies`.
    unless only_deps?
      formula_tap = formula.tap
      if (reason = formula_tap&.installation_restriction)
        raise CannotInstallFormulaError, "The installation of #{formula.full_name} has the tap #{formula_tap}\n" \
                                         "but this tap #{reason}"
      end
    end

    return if formula_only
    return if ignore_deps?

    compute_dependencies.each do |dep|
      dep_tap = dep.tap
      next unless (dep_reason = dep_tap&.installation_restriction)

      raise CannotInstallFormulaError, "The installation of #{formula.name} has a dependency #{dep.name}\n" \
                                       "from the #{dep_tap} tap but this tap #{dep_reason}"
    end
  end

  sig { params(formula_only: T::Boolean).void }
  def forbidden_formula_check(formula_only: false)
    forbidden_formulae = Set.new(Homebrew::EnvConfig.forbidden_formulae.to_s.split)
    return if forbidden_formulae.blank?

    owner = Homebrew::EnvConfig.forbidden_owner
    owner_contact = if (contact = Homebrew::EnvConfig.forbidden_owner_contact.presence)
      "\n#{contact}"
    end

    unless only_deps?
      formula_name = [formula.name, formula.full_name].find { |name| forbidden_formulae.include?(name) }

      if formula_name
        raise CannotInstallFormulaError, <<~EOS
          The installation of #{formula_name} was forbidden by #{owner}
          in `$HOMEBREW_FORBIDDEN_FORMULAE`.#{owner_contact}
        EOS
      end
    end

    return if formula_only
    return if ignore_deps?

    compute_dependencies.each do |dep|
      dep_name = if forbidden_formulae.include?(dep.name)
        dep.name
      elsif dep.tap.present? &&
            (dep_short_name = Utils.name_from_full_name(dep.name)) &&
            forbidden_formulae.include?(dep_short_name)
        dep_short_name
      else
        next
      end

      raise CannotInstallFormulaError, <<~EOS
        The installation of #{formula.name} has a dependency #{dep_name}
        but the #{dep_name} formula was forbidden by #{owner} in `$HOMEBREW_FORBIDDEN_FORMULAE`.#{owner_contact}
      EOS
    end
  end

  private

  sig { void }
  def install_required_dependencies
    return if ignore_deps?

    deps = compute_dependencies(use_cache: false)
    if (!DevelopmentTools.installed? || build_bottle?) &&
       (unbottled = unbottled_dependencies(deps)).presence
      # Check that each dependency in deps has a bottle available, terminating
      # abnormally with a UnbottledError if one or more don't.
      raise UnbottledError, unbottled
    end

    install_dependencies(deps)
  end

  sig { params(req: Requirement, build: BuildOptions, keep_build_test: T::Boolean).returns(T::Boolean) }
  def prune_requirement?(req, build, keep_build_test:)
    req.prune_from_option?(build) ||
      req.satisfied?(env: @env, cc: @cc, build_bottle: @build_bottle, bottle_arch: @bottle_arch) ||
      ((req.build? || req.test?) && !keep_build_test)
  end

  sig { params(args: T::Array[String]).void }
  def append_environment_args(args)
    if @env.present?
      args << "--env=#{@env}"
    elsif formula.env&.std? || formula.deps.select(&:build?).any? { |d| d.name == "scons" }
      args << "--env=std"
    end
  end

  sig { params(staging_path: T.nilable(Pathname), retain_tmp: T::Boolean).void }
  def build_in_sandbox(staging_path, retain_tmp:)
    with_env(HOMEBREW_BUILD_STAGING_PATH: staging_path, HOMEBREW_BUILD_FETCH_PHASE: nil) do
      Sandbox.run_or_fork(*build_args(formula_path), step: "building", retain_tmp:, debug: debug?) do |sandbox|
        add_build_sandbox_rules(sandbox, formula_path)
        if interactive?
          sandbox.allow_write_path(Dir.home)
        else
          sandbox.deny_read_home
        end
        sandbox.allow_write_xcode
        sandbox.allow_write_cellar(formula)
        if staging_path
          # `fetch` has already downloaded everything, so `install` stays
          # offline and off the download cache apart from the package manager
          # caches, which their offline modes still write to. System temporary
          # directories stay writable: macOS tooling (`mktemp`, clang's module
          # cache, Xcode's build service) writes to the per-user
          # `/private/var/folders` dirs via `confstr(3)`, ignoring `TMPDIR`.
          sandbox.allow_write_system_temp
          sandbox.allow_write_path(staging_path)
          Homebrew::PackageManagerCache.paths.each { |path| sandbox.allow_write_path(path) }
          sandbox.deny_all_network
        else
          sandbox.allow_write_temp_and_cache
          sandbox.deny_all_network unless formula.network_access_allowed?(:build)
        end
        sandbox.protect_homebrew_state
      end
    end
  end

  sig { params(pinned_siblings: T::Array[Formula]).void }
  def warn_about_pinned_siblings(pinned_siblings)
    pinned_siblings.each do |sibling|
      next if sibling.linked?
      next unless (warning = Caveats.new(sibling).pinned_sibling_text)

      opoo warning
    end
  end

  sig { params(bottle: Bottle, output_warning: T::Boolean).void }
  def warn_about_bottle_locations(bottle, output_warning:)
    return unless output_warning

    cellar = bottle.built_cellar.to_s
    prefix = Pathname(cellar).parent
    cause = if Homebrew::EnvConfig.no_relocate_build_prefix?
      "`HOMEBREW_NO_RELOCATE_BUILD_PREFIX` disables bottle build-prefix relocation."
    else
      "Your prefix `#{HOMEBREW_PREFIX}` is #{HOMEBREW_PREFIX.to_s.length} characters long, but this bottle " \
        "can only be relocated to a prefix with a maximum length of #{prefix.to_s.length} characters."
    end
    opoo <<~EOS
      Building #{formula.full_name} from source as the bottle needs:
      - `HOMEBREW_CELLAR=#{cellar}` (yours is #{HOMEBREW_CELLAR})
      - `HOMEBREW_PREFIX=#{prefix}` (yours is #{HOMEBREW_PREFIX})
      #{cause}
    EOS
  end

  sig { params(dep: Dependency, dep_formula: Formula).returns(T.nilable(T::Array[String])) }
  def installed_runtime_dependencies(dep, dep_formula)
    # `Build` expands the current formula's runtime dependencies, so they must all be installed.
    return if !dep.build? && dep_formula.runtime_dependencies(read_from_tab: false, undeclared: false)
                                        .any? { |runtime_dep| !runtime_dep.to_formula.opt_prefix.exist? }

    runtime_dependencies = dep_formula.any_installed_keg&.runtime_dependencies
    return if runtime_dependencies.nil?

    runtime_dependencies.map { |runtime_dep| runtime_dep["full_name"] }
  end

  sig { params(installer: FormulaInstaller, report_analytics: T::Boolean).void }
  def run_dependency_installer(installer, report_analytics:)
    # prelude only needed to populate bottle_tab_runtime_dependencies, fetching has already been done.
    installer.download_queue = download_queue if report_analytics
    installer.prelude
    Utils::Analytics.report_installs(formulae: [installer]) if report_analytics && verified_dependency?(installer)
    installer.install
    installer.finish(defer_signal: true)
  end

  sig { params(local_bottle_path: T.nilable(Pathname)).returns([T::Boolean, T.nilable(Downloadable)]) }
  def prepare_bottle_download(local_bottle_path)
    bottle_install = !only_deps? && local_bottle_path.nil? && pour_bottle?(output_warning: true)
    # We skip bottle installs from local bottle paths, as these are done in CI
    # as part of the build lifecycle before attestations are produced.
    bottle_download = @enqueued_bottle_download
    bottle_download = enqueue_bottle_download(stage: false) if bottle_download.nil? && bottle_install && @ran_prelude
    [bottle_install, bottle_download]
  end

  sig { params(tab: Tab, keg: Keg, cellar: T.any(Symbol, String), build_cellar: String, build_prefix: String).void }
  def relocate_bottle_prefix(tab, keg, cellar, build_cellar, build_prefix)
    unless tab.built_prefix
      build_cellar = cellar.to_s
      build_prefix = Pathname(build_cellar).parent.to_s
    end
    return if build_cellar == HOMEBREW_CELLAR.to_s && build_prefix == HOMEBREW_PREFIX.to_s

    return if Homebrew::EnvConfig.no_relocate_build_prefix?

    tab.relocated_build_prefix = build_prefix
    tab.relocated_files = keg.relocate_build_prefix(keg, build_prefix, HOMEBREW_PREFIX,
                                                    files: tab.binary_relocation_files)
    tab.write
  end

  sig { void }
  def install_etc_var_and_run_post_install
    formula.install_etc_var
    begin
      post_install if formula.post_install_steps_defined? || formula.post_install_defined?
    # The keg is already installed and linked, so finish it before stopping.
    rescue SignalException => e
      @deferred_signal = e
    end
  end

  sig { void }
  def report_skipped_post_install
    if build_bottle?
      ohai "Skipping 'post_install' while building a bottle"
    else
      ohai "Skipping 'post_install' on request"
    end
    puts "You can run it manually using:"
    puts "  brew postinstall #{formula.full_name}"
  end

  sig { params(dep_formula: Formula, tab: T.nilable(Tab)).void }
  def check_dependency_tap(dep_formula, tab)
    return if dep_formula.tap.blank? || tab.blank?

    tab_tap = tab.source["tap"]
    return if tab_tap.blank? || dep_formula.tap.to_s == tab_tap.to_s

    odie <<~EOS
      #{dep_formula} is already installed from #{tab_tap}!
      Please `brew uninstall #{dep_formula}` first.
    EOS
  end

  sig { returns(T::Boolean) }
  def retain_build_tmp? = keep_tmp? || debug_symbols? || interactive?

  # Warn if a more recent version of this formula is available in the tap.
  sig { void }
  def warn_if_newer_version_available
    return if quiet?

    latest = Formulary.factory(formula.full_name, force_bottle: force_bottle?).pkg_version
    return if formula.pkg_version >= latest

    opoo "#{formula.full_name} #{latest} is available and more recent than version #{formula.pkg_version}."
  rescue FormulaUnavailableError
    nil
  end

  sig { void }
  def update_build_environment
    case formula.name
    when "git"
      # let's reset Utils::Git.available? if we just installed git
      Utils::Git.clear_available_cache
    when "ca-certificates"
      # use installed ca-certificates when it's needed and available
      return unless Homebrew::EnvConfig.force_brewed_ca_certificates?

      ENV["SSL_CERT_FILE"] = ENV["GIT_SSL_CAINFO"] = (formula.pkgetc/"cert.pem").to_s
      ENV["GIT_SSL_CAPATH"] = formula.pkgetc.to_s
    when "curl"
      # use installed curl when it's needed and available
      return if DevelopmentTools.curl_handles_most_https_certificates?

      ENV["HOMEBREW_CURL"] = (formula.opt_bin/"curl").to_s
      Utils::Curl.clear_path_cache
    end
  end

  sig { params(formula: Formula, dependent: Formula, dep: Dependency, build: BuildOptions).returns(T::Boolean) }
  def prune_build_or_test_dependency?(formula, dependent, dep, build)
    return false if dep.test? && include_test? && @include_test_formulae.include?(dependent.full_name)
    return dep.test? unless dep.build?

    install_bottle_for?(dependent, build) || (!formula.head? && dependent.latest_version_installed?)
  end

  sig { void }
  def check_bottle_availability
    check_forced_bottle

    return unless Homebrew.default_prefix?
    return if build_from_source? || build_bottle? || formula.head? || !formula.tap&.core_tap?
    # Integration tests override homebrew-core locations
    return if ENV["HOMEBREW_INTEGRATION_TEST"] || pour_bottle?

    message = if !formula.pour_bottle? && (formula_message = formula.pour_bottle_check_unsatisfied_reason)
      formula_message = formula_message.sub(/\A./, &:downcase)

      <<~EOS
        #{formula}: #{formula_message}
      EOS
    # don't want to complain about no bottle available if doing an
    # upgrade/reinstall/dependency install (but do in the case the bottle
    # check fails)
    elsif fresh_install?(formula)
      <<~EOS
        #{formula}: no bottle available!
      EOS
    end
    return unless message

    message += <<~EOS
      If no compatible bottle is available, you can try to install from source with:
        brew install --build-from-source #{formula}
    EOS
    raise CannotInstallFormulaError, message
  end

  sig { returns(Tab) }
  def write_bottle_receipt
    Tab.clear_cache

    tab = Utils::Bottles.load_tab(formula)

    # fill in missing/outdated parts of the tab
    # keep in sync with Tab#to_bottle_hash
    tab.used_options = []
    tab.unused_options = []
    tab.built_as_bottle = true
    tab.poured_from_bottle = true
    tab.loaded_from_api = formula.loaded_from_api?
    tab.loaded_from_internal_api = formula.loaded_from_internal_api?
    tab.installed_on_request = installed_on_request?
    tab.time = Time.now.to_i
    tab.aliases = formula.aliases
    tab.arch = Hardware::CPU.arch
    tab.source["versions"]["stable"] = formula.stable&.version&.to_s
    tab.source["versions"]["version_scheme"] = formula.version_scheme
    tab.source["path"] = formula.specified_path.to_s
    tap = formula.tap
    tab.source["tap_git_head"] = tap&.installed? ? tap.git_head : nil
    tab.tap = tap
    tab.write
    tab
  end

  sig { void }
  def check_cyclic_dependencies
    # `recursive_dependencies` trims cyclic dependencies, so we do one level and take the recursive deps of that.
    names = [formula.name, formula.full_name]
    cyclic_dependencies = formula.deps.filter_map do |dep|
      recursive_deps = dep.to_formula.recursive_dependencies
      if names.include?(dep.name)
        "#{formula.full_name} depends on itself directly"
      elsif recursive_deps.any? { |rdep| names.include?(rdep.name) }
        "#{formula.full_name} depends on itself via #{dep.name}"
      end
    end

    return if cyclic_dependencies.blank?

    raise CannotInstallFormulaError, <<~EOS
      #{formula.full_name} contains a recursive dependency on itself:
        #{cyclic_dependencies.join("\n  ")}
    EOS
  end

  sig { void }
  def install_from_source
    build
    Tab.clear_cache
    clean

    require "formulary/installed_json"

    keg = Keg.new(formula.prefix)
    unless Formulary::InstalledJSON.store(formula, keg)
      formula_contents = if (local_bottle_path = formula.local_bottle_path)
        Utils::Bottles.formula_contents local_bottle_path, name: formula.name
      else
        formula.path.read
      end
      brew_prefix = formula.prefix/".brew"
      brew_prefix.mkpath
      json = formula.path.extname == ".jsonc"
      recipe = Utils::Bottles.without_bottle_stanza(formula_contents, Formulary.class_s(formula.name), json:)
      (brew_prefix/"#{formula.name}#{formula.path.extname}").atomic_write(recipe)
    end

    tab = keg.tab
    tab.installed_on_request = installed_on_request?
    tab.write
  end

  sig { params(keg: Keg).void }
  def update_install_metadata(keg)
    # Update tab with actual runtime dependencies
    tab = keg.tab
    Tab.clear_cache
    f_runtime_deps = formula.runtime_dependencies(read_from_tab: false)
    tab.runtime_dependencies = Tab.runtime_deps_hash(formula, f_runtime_deps)
    tab.write

    # Update packaged SBOM metadata or write a source-install SBOM.
    if @poured_bottle
      if (install_time = tab.time)
        require "sbom"
        SBOM.update_pour_metadata(
          SBOM.spdxfile(formula),
          homebrew_version: HOMEBREW_VERSION,
          time:             install_time,
          supplement:       selected_bottle&.sbom_supplement,
        )
      end
    elsif Homebrew::EnvConfig.sbom? && !build_bottle?
      require "sbom"
      sbom = SBOM.create(formula, tab)
      sbom.write(validate: Homebrew::EnvConfig.developer?)
    end
  end

  sig { void }
  def stage_bottle
    downloadable_object = downloadable
    HOMEBREW_CELLAR.cd do
      ohai "Pouring #{downloadable_object.downloader.basename}"

      formula.rack.mkpath

      # Download queue may have already extracted the bottle to a temporary directory.
      # We cannot rely on `download_queue` here as dependencies may be poured by another installer.
      if downloadable_object.is_a?(Bottle) && downloadable_object.staged_from_download_queue?
        bottle_tmp_keg = downloadable_object.staged_path_from_download_queue
        FileUtils.rm(downloadable_object.staged_path_from_download_queue_marker)
        FileUtils.mv(bottle_tmp_keg, formula.prefix)
        rmdir_if_possible(bottle_tmp_keg.parent)
      elsif downloadable_object.is_a?(Bottle)
        # Discard anything unexpected under the temporary Cellar path, then
        # verify and extract afresh, refetching if the cached bottle is corrupt.
        downloadable_object.purge_staged_from_download_queue
        # A bottle the download queue dropped (e.g. after a failed fetch) is
        # poured from a fresh fetch that the queue never verified.
        if verify_bottle_attestation? && downloadable_object.phase != :verified
          begin
            downloadable_object.fetch_tab(quiet: true)
            platform_manifest = downloadable_object.github_packages_platform_manifest_resource
            platform_manifest.fetch(quiet: true) if platform_manifest && !platform_manifest.downloaded_and_valid?
          rescue DownloadError
            # As in the download queue, only a bottle of a tap that attests has to have an attestation.
            raise if Homebrew::Attestation.attesting_tap?(downloadable_object)
          end
          downloadable_object.verifying!
          Utils::Attestation.check_attestation(downloadable_object, quiet: true)
          downloadable_object.verified!
        end
        downloadable_object.stage
      else
        downloadable_object.downloader.stage
      end
    end
  end

  sig { params(message: String).void }
  def report_linkage_failure(message)
    ofail "Failed to fix install linkage"
    puts message
    puts "The formula built, but you may encounter issues using it or linking other"
    puts "formulae against it."

    @show_summary_heading = true
  end

  sig { params(other: Formula).returns(T::Boolean) }
  def same_formula?(other)
    # We intentionally don't compare classes here:
    # from-API-JSON and from-source formula classes are not equal but we
    # want to equate them to be the same thing here given mixing bottle and
    # from-source installs of the same formula within the same operation
    # doesn't make sense.
    other.full_name == formula.full_name && other.active_spec_sym == formula.active_spec_sym
  end

  sig { returns(T::Boolean) }
  def auto_link_versioned_keg_only?
    return false unless installed_on_request?
    return false unless formula.keg_only?
    return false unless formula.keg_only_reason&.versioned_formula?
    return false if formula.any_version_installed?

    if formula.tap.nil? && formula.link_overwrite_related_formula_names.intersect?(Formula.installed_formula_names)
      # A sibling in the Cellar may no longer have a formula definition in a tap.
      return false
    end
    return false if formula.link_overwrite_formulae.any? do |related_formula|
      related_formula.any_version_installed? ||
      (related_formula.name == formula.unversioned_formula_name && related_formula.keg_only?)
    end

    true
  end

  sig { void }
  def lock
    return unless self.class.locked.empty?

    @hold_locks = true
    unless ignore_deps?
      formula.recursive_dependencies.each do |dep|
        self.class.locked << dep.to_formula
      end
    end
    self.class.locked.unshift(formula)
    self.class.locked.uniq!
    self.class.locked.each(&:lock)
  end

  sig { void }
  def unlock
    return unless @hold_locks

    self.class.locked.each(&:unlock)
    self.class.locked.clear
    @hold_locks = false
  end

  sig { void }
  def puts_requirement_messages
    return if @requirement_messages.empty?

    $stderr.puts @requirement_messages
  end

  sig { void }
  def check_forced_bottle
    return if !force_bottle? || pour_bottle?

    raise CannotInstallFormulaError, "`--force-bottle` passed but #{formula.full_name} has no bottle!"
  end
end

require "extend/os/formula_installer"
