# typed: strict
# frozen_string_literal: true

module Cask
  class Installer
    sig { void }
    def prelude
      # Check every time as a conflicting cask may have been installed since, e.g. earlier in the same command.
      check_conflicts
      return if @ran_prelude

      check_deprecate_disable
      check_requirements
      # Dependencies need the downloaded container, so they are checked after
      # downloading rather than downloading outside the download queue here.
      forbidden_tap_check(cask_only: true)
      forbidden_cask_and_formula_check(cask_only: true)
      forbidden_cask_artifacts_check

      @ran_prelude = true
    end

    # load the same cask file that was used for installation, if possible
    sig { void }
    def load_installed_caskfile!
      previous_cask = @cask
      Migrator.migrate_if_needed(@cask)

      installed_caskfile = @cask.installed_caskfile
      @installed_uninstall_artifacts_missing = installed_caskfile.is_a?(Pathname) &&
                                               installed_uninstall_artifacts_missing?(installed_caskfile)

      return unless installed_caskfile&.exist?

      tab = CaskLoader.load_installed_tab(@cask)
      tap = tab.tap
      tap ||= @cask.tap
      if installed_caskfile.extname == ".rb" &&
         Homebrew::EnvConfig.require_tap_trust? &&
         tap &&
         !Homebrew::Trust.trusted?(:cask, "#{tap.name}/#{@cask.token}")
        opoo "Skipping loading untrusted Cask #{tap.name}/#{@cask.token}; uninstalling recorded artifacts only."

        @default_uninstall_artifacts ||= recorded_uninstall_artifacts(tab)
        return
      end

      begin
        @cask = CaskLoader.load_from_installed_caskfile(installed_caskfile)
        return
      rescue CaskInvalidError, CaskUnavailableError, MethodDeprecatedError, JSON::ParserError
        # could be caused by trying to load outdated or deleted caskfile
      end

      recovered_cask = CaskLoader.recover_from_installed_caskfile(installed_caskfile, tab:, fallback_cask: @cask)
      # otherwise we default to the current cask
      @cask = recovered_cask if recovered_cask
    ensure
      restore_cask_temp(previous_cask)
    end

    private

    sig { params(previous_cask: T.nilable(Cask)).void }
    def restore_cask_temp(previous_cask)
      return unless previous_cask

      @cask.temp = previous_cask.temp
      previous_cask.temp = nil if !reinstall? && !upgrade? && !@cask.equal?(previous_cask)
    end

    sig { params(tab: Tab).returns(ArtifactSet) }
    def recorded_uninstall_artifacts(tab)
      dsl = DSL.new(@cask)
      default_uninstall_artifact_keys = DSL::ACTIVATABLE_ARTIFACT_CLASSES.filter_map do |klass|
        next if [Artifact::Uninstall, Artifact::Zap].include?(klass)
        next if !klass.method_defined?(:uninstall_phase) && !klass.method_defined?(:post_uninstall_phase)

        klass.dsl_key
      end.to_set
      Array(tab.uninstall_artifacts).each do |artifact_entry|
        next unless artifact_entry.is_a?(Hash)

        artifact_entry.each do |raw_key, raw_args|
          dsl_key = raw_key.to_sym
          next unless default_uninstall_artifact_keys.include?(dsl_key)

          args = Array(raw_args)
          if args.last.is_a?(Hash)
            dsl.public_send(
              dsl_key,
              *args[...-1],
              **args.last.transform_keys(&:to_sym),
            )
          else
            dsl.public_send(dsl_key, *args)
          end
        end
      end
      dsl.artifacts
    end

    sig { params(installed_caskfile: Pathname).returns(T::Boolean) }
    def installed_uninstall_artifacts_missing?(installed_caskfile)
      return false if installed_caskfile.extname != ".json"

      !CaskLoader.load_installed_json(installed_caskfile)&.key?("artifacts")
    end
  end
end
