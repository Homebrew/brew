# typed: strict
# frozen_string_literal: true

module Cask
  class Installer
    sig { params(predecessor: T.nilable(Cask), keep_on_failure: T::Boolean).void }
    def install_artifacts(predecessor: nil, keep_on_failure: false)
      already_installed_artifacts = []

      odebug "Installing artifacts"

      artifacts.each do |artifact|
        next unless artifact.respond_to?(:install_phase)

        odebug "Installing artifact of class #{artifact.class}"

        next if artifact.is_a?(Artifact::Binary) && !binaries?

        artifact = T.cast(
          artifact,
          T.any(
            Artifact::AbstractFlightBlock,
            Artifact::DesktopEntry,
            Artifact::GeneratedCompletion,
            Artifact::GeneratedScript,
            Artifact::Installer,
            Artifact::KeyboardLayout,
            Artifact::Mdimporter,
            Artifact::Moved,
            Artifact::PostflightSteps,
            Artifact::PreflightSteps,
            Artifact::Pkg,
            Artifact::Qlplugin,
            Artifact::Symlinked,
          ),
        )

        artifact.install_phase(
          command: @command, verbose: verbose?, adopt: adopt?, auto_updates: @cask.auto_updates,
          force: force?, predecessor:
        )
        already_installed_artifacts.unshift(artifact)
      end

      save_config_file
      save_download_sha if @cask.version&.latest?
    rescue => e
      # A failed rollback keeps what it restored: purging here would delete
      # the only remaining copy of the previously installed version.
      raise if keep_on_failure

      begin
        already_installed_artifacts&.each do |artifact|
          next if artifact.is_a?(Artifact::Moved) && artifact.adopted?

          if artifact.respond_to?(:uninstall_phase)
            odebug "Reverting installation of artifact of class #{artifact.class}"
            artifact.uninstall_phase(command: @command, verbose: verbose?, force: force?)
          end

          next unless artifact.respond_to?(:post_uninstall_phase)

          odebug "Reverting installation of artifact of class #{artifact.class}"
          artifact.post_uninstall_phase(command: @command, verbose: verbose?, force: force?)
        end
      ensure
        purge_versioned_files
        raise e
      end
    end

    sig {
      params(clear: T::Boolean, successor: T.nilable(Cask), quit: T::Boolean, zap_stanzas: T::Array[Artifact::Zap])
        .void
    }
    def uninstall_artifacts(clear: false, successor: nil, quit: true, zap_stanzas: [])
      if !reinstall? && !upgrade? && @installed_uninstall_artifacts_missing && artifacts.empty?
        opoo <<~EOS
          No uninstall artifact metadata is available for Cask '#{@cask}'.
          Homebrew will remove its records, but files installed by the Cask may remain.
        EOS
      end

      odebug "Uninstalling artifacts"
      artifact_count = ::Utils.pluralize("artifact", artifacts.length, include_count: true)
      odebug "#{artifact_count} defined", artifacts

      directive_artifacts = [*artifacts.grep(Artifact::Uninstall), *zap_stanzas]

      uninstall_artifacts = artifacts.grep_v(Artifact::AbstractUninstall).select { |artifact| artifact.respond_to?(:uninstall_phase) }
      preflight, removable = T.cast(
        uninstall_artifacts,
        T::Array[
          T.any(
            Artifact::AbstractFlightBlock,
            Artifact::DesktopEntry,
            Artifact::GeneratedCompletion,
            Artifact::KeyboardLayout,
            Artifact::Moved,
            Artifact::PostflightSteps,
            Artifact::PreflightSteps,
            Artifact::Qlplugin,
            Artifact::Symlinked,
            Artifact::UninstallPostflightSteps,
            Artifact::UninstallPreflightSteps,
          ),
        ],
      ).partition do |artifact|
        order = artifact.sort_order
        uninstall_order = order.fetch(Artifact::Uninstall)
        order.fetch(artifact.class, uninstall_order) < uninstall_order
      end

      preflight.each do |artifact|
        odebug "Uninstalling artifact of class #{artifact.class}"
        artifact.uninstall_phase(command: @command, verbose: verbose?, skip: clear, force: force?, successor:,
                                 upgrade: upgrade?, reinstall: reinstall?)
      end

      Artifact::AbstractUninstall.dispatch_directives(directive_artifacts, command: @command, force: force?,
                                                      successor:, upgrade: upgrade?, reinstall: reinstall?, quit:)

      removable.each do |artifact|
        odebug "Uninstalling artifact of class #{artifact.class}"
        artifact.uninstall_phase(command: @command, verbose: verbose?, skip: clear, force: force?, successor:,
                                 upgrade: upgrade?, reinstall: reinstall?)
      end

      Artifact::AbstractUninstall.dispatch_directives(directive_artifacts, command: @command, deferred: true,
                                                                           force: force?, successor:)
    end
  end
end
