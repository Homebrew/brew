# typed: strict
# frozen_string_literal: true

require "find"
require "utils/bottles"
require "utils/output"
require "utils/path"
require "installed_dependents"
require "package_manager_cache"
require "stringio"

require "formula"

module Homebrew
  # Helper class for cleaning up the Homebrew cache.
  class Cleanup
    extend Utils::Output::Mixin
    extend Utils::Path
    include Utils::Output::Mixin
    include Utils::Path

    CLEANUP_DEFAULT_DAYS = T.let(Homebrew::EnvConfig.cleanup_periodic_full_days.to_i.freeze, Integer)
    GH_ACTIONS_ARTIFACT_CLEANUP_DAYS = 3
    private_constant :CLEANUP_DEFAULT_DAYS, :GH_ACTIONS_ARTIFACT_CLEANUP_DAYS

    class InstallCleanupOutput
      sig { params(output: T.any(IO, StringIO), heading: String).void }
      def initialize(output, heading)
        @output = output
        @heading = heading
        @mutex = T.let(Thread::Mutex.new, Thread::Mutex)
        @printed = T.let(false, T::Boolean)
      end

      sig { params(line: String).void }
      def puts(line)
        @mutex.synchronize do
          @output.puts @heading unless @printed
          @printed = true
          @output.puts line
        end
      end

      sig { returns(T::Boolean) }
      def printed? = @printed
    end
    private_constant :InstallCleanupOutput

    PERIODIC_CLEAN_FILE = T.let((HOMEBREW_CACHE/".cleaned").freeze, Pathname)

    sig { returns(T::Array[String]) }
    attr_reader :args

    sig { returns(Integer) }
    attr_reader :days

    sig { returns(Pathname) }
    attr_reader :cache

    sig { returns(Integer) }
    attr_reader :disk_cleanup_size

    sig {
      params(
        args:    String,
        dry_run: T::Boolean,
        scrub:   T::Boolean,
        days:    T.nilable(Integer),
        cache:   Pathname,
        output:  T.any(IO, StringIO, InstallCleanupOutput),
      ).void
    }
    def initialize(*args, dry_run: false, scrub: false, days: nil, cache: HOMEBREW_CACHE, output: $stdout)
      @disk_cleanup_size = T.let(0, Integer)
      @args = args
      @dry_run = dry_run
      @scrub = scrub
      @prune = T.let(days.present?, T::Boolean)
      days ||= Homebrew::EnvConfig.cleanup_max_age_days.to_i
      @days = T.let(days, Integer)
      @cache = cache
      @output = output
      @cleaned_up_paths = T.let(Set.new, T::Set[Pathname])
      @warned_untrusted = T.let(Set.new, T::Set[String])
      @formula_cache_paths = T.let(nil, T.nilable(T::Hash[String, T::Array[Pathname]]))
    end

    sig { returns(T::Boolean) }
    def dry_run? = @dry_run

    sig { returns(T::Boolean) }
    def prune? = @prune

    sig { returns(T::Boolean) }
    def scrub? = @scrub

    sig { params(quiet: T::Boolean, periodic: T::Boolean).void }
    def clean!(quiet: false, periodic: false)
      require "cask/cask_loader"

      if args.empty?
        Formula.installed
               .sort_by(&:name)
               .reject { |f| Cleanup.skip_clean_formula?(f) }
               .each do |formula|
          # Don't `cleanup_unreferenced` here for each formula.
          # Instead, let it be run once `cleanup_cache` below.
          cleanup_formula(formula, quiet:, ds_store: false, cache_db: false, cleanup_unreferenced: false)
        end

        if periodic
          Cask::Caskroom.casks.sort_by(&:full_name).each do |cask|
            cleanup_cask(cask, ds_store: false, cleanup_unreferenced: false)
          end
        end

        if ENV["HOMEBREW_AUTOREMOVE"].present?
          opoo "Homebrew removes unused dependencies by default. You can unset `HOMEBREW_AUTOREMOVE`.\n" \
               "To keep unused dependencies, set `HOMEBREW_NO_AUTOREMOVE=1`."
        end
        Cleanup.autoremove(dry_run: dry_run?) unless Homebrew::EnvConfig.no_autoremove?

        cleanup_cache
        cleanup_empty_api_source_directories
        cleanup_bootsnap
        cleanup_logs
        cleanup_temp_staging
        cleanup_reinstall_kegs
        cleanup_lockfiles
        cleanup_python_site_packages
        prune_prefix_symlinks_and_directories

        unless dry_run?
          cleanup_cache_db
          rm_ds_store
          HOMEBREW_CACHE.mkpath
          FileUtils.touch PERIODIC_CLEAN_FILE
        end

        # Cleaning up Ruby needs to be done last to avoid requiring additional
        # files afterwards. Additionally, don't allow it on periodic cleans to
        # avoid having to try to do a `brew install` when we've just deleted
        # the running Ruby process...
        return if periodic

        cleanup_portable_ruby
      else
        args.each do |arg|
          cleanup_named_package(arg)
        end
      end
    end

    private

    sig { params(arg: String).void }
    def cleanup_named_package(arg)
      formula = begin
        Formulary.resolve(arg)
      rescue FormulaUnavailableError, TapFormulaAmbiguityError
        nil
      end

      cask = begin
        Cask::CaskLoader.load(arg)
      rescue Cask::CaskError
        nil
      end

      if formula && Cleanup.skip_clean_formula?(formula)
        onoe "Refusing to clean #{formula} because it is listed in " \
             "#{Tty.bold}HOMEBREW_NO_CLEANUP_FORMULAE#{Tty.reset}!"
      elsif formula
        cleanup_formula(formula)
      end
      cleanup_cask(cask) if cask
    end
  end

  require_relative "cleanup/cache_status"
  require_relative "cleanup/stale_packages"
  require_relative "cleanup/installation"
  require_relative "cleanup/packages"
  require_relative "cleanup/downloads"
  require_relative "cleanup/cache"
  require_relative "cleanup/ruby"
  require_relative "cleanup/prefix"
  require_relative "cleanup/autoremove"
  require_relative "cleanup/preview"
end

require "extend/os/cleanup"
