# typed: strict
# frozen_string_literal: true

module Utils
  module Analytics
    sig {
      params(measurement: Symbol, package_name: String, tap_name: String,
             on_request: T::Boolean, options: String, batches: T.nilable(T::Array[String])).void
    }
    def self.report_package_event(measurement, package_name:, tap_name:, on_request: false, options: "", batches: nil)
      return if not_this_run? || disabled?

      # ensure options are removed (by `.compact` below) if empty
      options = nil if options.blank?

      # Tags must have low cardinality.
      tags = default_package_tags.merge(on_request:)

      # Fields can have high cardinality.
      fields = default_package_fields.merge(package: package_name, tap_name:, options:)
                                     .compact

      report_influx(measurement, tags, fields, batches:)
    end

    # Report one batch per completed fetch, giving explicitly requested formulae precedence over dependencies.
    sig { params(formulae: T::Array[::FormulaInstaller], casks: T::Array[::Cask::Installer]).void }
    def self.report_installs(formulae: [], casks: [])
      return if not_this_run? || disabled?

      batches = T.let([], T::Array[String])
      requested = formulae.reject(&:only_deps?)
      dependencies = formulae.flat_map(&:verified_dependency_installers)
      (requested + dependencies).uniq { |fi| fi.formula.full_name }.each do |fi|
        formula = fi.formula
        next unless (tap = formula.tap)&.should_report_analytics?

        report_package_event(:formula_install, package_name: formula.name, tap_name: tap.name,
                             on_request: fi.installed_on_request?, options: fi.display_options(formula).join(" "),
                             batches:)
      rescue
        # An unreadable receipt should only affect the package that owns it.
        next
      end
      casks.each do |installer|
        next if installer.download_failed?

        cask = installer.cask
        next unless (tap = cask.tap)&.should_report_analytics?

        report_package_event(:cask_install, package_name: cask.token, tap_name: tap.name, on_request: true,
                             batches:)
      end
      batches.each { |body| write_influx(body) }
    end

    sig { params(exception: BuildError).void }
    def self.report_build_error(exception)
      return if not_this_run? || disabled?

      formula = exception.formula
      return unless formula

      tap = formula.tap
      return unless tap
      return unless tap.should_report_analytics?

      options = exception.options.to_a.compact.map(&:to_s).sort.uniq.join(" ")
      report_package_event(:build_error, package_name: formula.name, tap_name: tap.name, options:)
    end

    sig { params(command_instance: Homebrew::AbstractCommand).void }
    def self.report_command_run(command_instance)
      return if not_this_run? || disabled?

      command = command_instance.class.command_name
      sampled = SAMPLED_COMMANDS.include?(command) && !debug_reporting?
      return if sampled && Random.rand(COMMAND_SAMPLE_RATE).positive?

      options_array = command_instance.args.options_only.to_a.compact

      # Strip out any flag values to reduce cardinality and preserve privacy.
      options_array.map! { |option| option.sub(/=.*/m, "=") }

      # Strip out --with-* and --without-* options
      options_array.reject! { |option| option.match(/^--with(?:out)?-/) }

      options = options_array.sort.uniq.join(" ")

      # Tags must have low cardinality.
      tags = {
        command:,
        ci:        ENV["CI"].present?,
        devcmdrun: Homebrew::EnvConfig.devcmdrun?,
        developer: Homebrew::EnvConfig.developer?,
      }
      if ENV_CONFIG_COMMANDS.include?(command)
        variables = Homebrew::EnvConfig::ANALYTICS_VARIABLES
        env_config = variables.fetch(Random.rand(variables.length))
        tags[:env_config] = env_config.to_s
        tags[:env_config_state] = if Homebrew::EnvConfig.user_set_variable?(env_config)
          Homebrew::EnvConfig.non_default_variable?(env_config) ? "non_default" : "default"
        else
          "unset"
        end
      end

      # Fields can have high cardinality.
      fields = { options: }
      fields[:sample_rate] = COMMAND_SAMPLE_RATE.to_s if sampled

      report_influx(:command_run, tags, fields)
    end

    sig { params(step_command_short: String, passed: T::Boolean).void }
    def self.report_test_bot_test(step_command_short, passed)
      return if not_this_run? || disabled?
      return if ENV["HOMEBREW_TEST_BOT_ANALYTICS"].blank?

      # Tags must have low cardinality.
      tags = {
        passed:,
        arch:   HOMEBREW_PHYSICAL_PROCESSOR,
        os:     HOMEBREW_SYSTEM,
      }

      # Strip out any flag values to reduce cardinality and preserve privacy.
      # Sort options to ensure consistent ordering and improve readability.
      command_and_package, options =
        step_command_short.split
                          .map { |arg| arg.sub(/=.*/, "=") }
                          .partition { |arg| !arg.start_with?("-") }
      command = (command_and_package + options.sort).join(" ")

      # Fields can have high cardinality.
      fields = { command: }

      report_influx(:test_bot_test, tags, fields)
    end
  end
end
