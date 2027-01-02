# typed: strict
# frozen_string_literal: true

module Homebrew
  class Cleanup
    sig { params(formulae: T::Array[Formula]).returns(T::Array[Formula]) }
    def self.install_cleanup_formulae(formulae)
      return [] if Homebrew::EnvConfig.no_install_cleanup?

      formulae.select do |formula|
        formula.latest_version_installed? && !skip_clean_formula?(formula)
      end
    end

    sig { params(formula: Formula).void }
    def self.install_formula_clean!(formula)
      return if install_cleanup_formulae([formula]).blank?

      output = StringIO.new
      Cleanup.new(output:).cleanup_formula(formula, quiet: true)
      return if output.string.empty?

      ohai "Running `brew cleanup #{formula}`..."
      puts_no_install_cleanup_disable_message_if_not_already!
      print output.string
    end

    sig { params(formulae: T::Array[Formula], casks: T::Array[Cask::Cask]).void }
    def self.install_clean!(formulae: [], casks: [])
      return if Homebrew::EnvConfig.no_install_cleanup?

      formulae = install_cleanup_formulae(formulae).uniq(&:full_name)
      casks = casks.uniq(&:full_name)
      packages = formulae + casks
      return if packages.empty?

      output = InstallCleanupOutput.new($stdout, oh1_title("Cleanup"))
      Utils.parallel_map(packages) do |package|
        cleanup = Cleanup.new(output:)
        case package
        when Formula
          cleanup.cleanup_formula(package, quiet: true, cache_db: false, cleanup_unreferenced: false)
        when Cask::Cask
          cleanup.cleanup_cask(package, cleanup_unreferenced: false)
        else
          # simplecov:disable
          T.absurd(package)
          # simplecov:enable
        end
      end

      Cleanup.new.cleanup_cache_db if formulae.present?
      Cleanup.new(output:).cleanup_unreferenced_downloads

      return unless output.printed?

      puts_no_install_cleanup_disable_message_if_not_already!
    end

    sig { void }
    def self.puts_no_install_cleanup_disable_message
      return if Homebrew::EnvConfig.no_env_hints?
      return if Homebrew::EnvConfig.no_install_cleanup?

      puts "To skip automatic cleanup, set `HOMEBREW_NO_INSTALL_CLEANUP=1`."
      puts "Hide these hints with `HOMEBREW_NO_ENV_HINTS=1` (see `man brew`)."
    end

    sig { void }
    def self.puts_no_install_cleanup_disable_message_if_not_already!
      return if @puts_no_install_cleanup_disable_message_if_not_already

      puts_no_install_cleanup_disable_message
      @puts_no_install_cleanup_disable_message_if_not_already = T.let(true, T.nilable(TrueClass))
    end

    sig { params(formula: Formula).returns(T::Boolean) }
    def self.skip_clean_formula?(formula)
      no_cleanup_formula = Homebrew::EnvConfig.no_cleanup_formulae
      return false if no_cleanup_formula.blank?

      @skip_clean_formulae ||= T.let(no_cleanup_formula.split(","), T.nilable(T::Array[String]))
      @skip_clean_formulae.include?(formula.name) || @skip_clean_formulae.intersect?(formula.aliases)
    end

    sig { returns(T::Boolean) }
    def self.periodic_clean_due?
      return false if Homebrew::EnvConfig.no_install_cleanup?

      unless PERIODIC_CLEAN_FILE.exist?
        HOMEBREW_CACHE.mkpath
        FileUtils.touch PERIODIC_CLEAN_FILE
        return false
      end

      PERIODIC_CLEAN_FILE.mtime < (DateTime.now - CLEANUP_DEFAULT_DAYS).to_time
    end

    sig { params(dry_run: T::Boolean).void }
    def self.periodic_clean!(dry_run: false)
      return if Homebrew::EnvConfig.no_install_cleanup?
      return unless periodic_clean_due?

      if dry_run
        oh1 "Would run `brew cleanup` which has not been run in the last #{CLEANUP_DEFAULT_DAYS} days"
      else
        oh1 "`brew cleanup` has not been run in the last #{CLEANUP_DEFAULT_DAYS} days, running now..."
      end

      puts_no_install_cleanup_disable_message
      return if dry_run

      Cleanup.new.clean!(quiet: true, periodic: true)
    end
  end
end
