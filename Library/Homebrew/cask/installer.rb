# typed: strict
# frozen_string_literal: true

require "utils/text"

require "formula_installer"
require "unpack_strategy"
require "utils/topological_hash"
require "utils/analytics"
require "utils/output"
require "utils/path"

require "api/cask_download"
require "cask/config"
require "cask/dsl"
require "cask/download"
require "cask/migrator"
require "cask/quarantine"
require "cask/tab"
require "trust"

module Cask
  # Installer for a {Cask}.
  class Installer
    extend ::Utils::Output::Mixin
    include ::Utils::Output::Mixin
    include ::Utils::Path

    sig { returns(::Cask::Cask) }
    attr_reader :cask

    sig {
      params(
        cask: ::Cask::Cask, command: T.class_of(SystemCommand), force: T::Boolean, adopt: T::Boolean,
        skip_cask_deps: T::Boolean, binaries: T::Boolean, verbose: T::Boolean, zap: T::Boolean,
        require_sha: T::Boolean, upgrade: T::Boolean, reinstall: T::Boolean,
        installed_on_request: T::Boolean, top_level: T::Boolean, verify_download_integrity: T::Boolean,
        quiet: T::Boolean, download_queue: Homebrew::DownloadQueue, defer_fetch: T::Boolean,
        default_uninstall_artifacts: T.nilable(ArtifactSet)
      ).void
    }
    def initialize(cask, command: SystemCommand, force: false, adopt: false,
                   skip_cask_deps: false, binaries: true, verbose: false,
                   zap: false, require_sha: false, upgrade: false, reinstall: false,
                   installed_on_request: true, top_level: true,
                   verify_download_integrity: true, quiet: false,
                   download_queue: Homebrew::DownloadQueue.default, defer_fetch: false,
                   default_uninstall_artifacts: nil)
      @metadata_subdir = T.let(nil, T.nilable(Pathname))

      @cask = cask
      @command = command
      @force = force
      @adopt = adopt
      @skip_cask_deps = skip_cask_deps
      @binaries = binaries
      @verbose = verbose
      @zap = zap
      @require_sha = require_sha
      @reinstall = reinstall
      @upgrade = upgrade
      @installed_on_request = installed_on_request
      @top_level = top_level
      @verify_download_integrity = verify_download_integrity
      @quiet = quiet
      @download_queue = download_queue
      @defer_fetch = defer_fetch
      # Restricts what `#uninstall` removes, for artifacts that are shared with a cask
      # which must be kept installed.
      @default_uninstall_artifacts = default_uninstall_artifacts
      @ran_prelude = T.let(false, T::Boolean)
      @cask_and_formula_dependencies = T.let(nil, T.nilable(T::Array[T.any(Formula, ::Cask::Cask)]))
      @dependency_cask_installers = T.let(nil, T.nilable(T::Array[Installer]))
      @dependency_formula_installers = T.let(nil, T.nilable(T::Array[FormulaInstaller]))
      @dependencies_enqueued = T.let(false, T::Boolean)
      @download_failed = T.let(false, T::Boolean)
      @installed_uninstall_artifacts_missing = T.let(false, T::Boolean)
    end

    sig { returns(T::Boolean) }
    def adopt? = @adopt

    sig { returns(T::Boolean) }
    def binaries? = @binaries

    sig { returns(T::Boolean) }
    def force? = @force

    sig { returns(T::Boolean) }
    def download_failed? = @download_failed

    sig { void }
    def download_failed! = @download_failed = true

    sig { returns(T::Array[Installer]) }
    def dependency_cask_installers = @dependency_cask_installers || []

    sig { returns(T::Boolean) }
    def installed_on_request? = @installed_on_request

    sig { returns(T::Boolean) }
    def quiet? = @quiet

    sig { returns(T::Boolean) }
    def reinstall? = @reinstall

    sig { returns(T::Boolean) }
    def require_sha? = @require_sha

    sig { returns(T::Boolean) }
    def skip_cask_deps? = @skip_cask_deps

    sig { returns(T::Boolean) }
    def upgrade? = @upgrade

    sig { returns(T::Boolean) }
    def verbose? = @verbose

    sig { returns(T::Boolean) }
    def zap? = @zap

    sig { params(cask: ::Cask::Cask).returns(T.nilable(String)) }
    def self.caveats(cask)
      odebug "Printing caveats"

      caveats = record_caveats(cask)
      return unless caveats

      <<~EOS
        #{ohai_title "Caveats"}
        #{caveats}
      EOS
    end

    sig { params(cask: ::Cask::Cask).returns(T.nilable(String)) }
    def self.record_caveats(cask)
      caveats = cask.caveats
      return if caveats.empty?

      Homebrew.messages.record_caveats(cask.token, caveats)
      caveats
    end

    sig { params(quiet: T.nilable(T::Boolean), timeout: T.nilable(T.any(Integer, Float))).void }
    def fetch(quiet: nil, timeout: nil)
      odebug "Cask::Installer#fetch"

      prelude

      download(quiet:, timeout:) unless @defer_fetch

      satisfy_cask_and_formula_dependencies
    end

    sig { void }
    def stage
      odebug "Cask::Installer#stage"

      Caskroom.ensure_caskroom_exists

      queued_staged_path = downloader.staged_path_from_download_queue
      queued_staged_marker = downloader.staged_path_from_download_queue_marker
      if @defer_fetch && queued_staged_marker.exist? && !@cask.staged_path.exist?
        @cask.staged_path.dirname.mkpath
        FileUtils.mv(queued_staged_path, @cask.staged_path)
        downloader.purge_staged_from_download_queue(command: @command)
      else
        downloader.purge_staged_from_download_queue(command: @command) if @defer_fetch
        extract_primary_container
        process_rename_operations
      end
      save_caskfile
    rescue => e
      downloader.purge_staged_from_download_queue(command: @command) if @defer_fetch
      purge_versioned_files
      raise e
    end

    sig { void }
    def install
      completed = false
      raise CaskError, "Download failed for #{@cask}." if download_failed?

      start_time = Time.now
      odebug "Cask::Installer#install"

      Migrator.migrate_if_needed(@cask)

      old_config = @cask.config
      predecessor = @cask if reinstall? && @cask.installed?

      prelude

      record_caveats
      fetch
      uninstall_existing_cask if reinstall?

      backup if force? && @cask.staged_path.exist? && @cask.metadata_versioned_path.exist?

      oh1 "Installing Cask #{Formatter.identifier(@cask)}"
      stage

      @cask.config = @cask.default_config.merge(old_config)

      install_artifacts(predecessor:)

      tab = Tab.create(@cask)
      tab.installed_on_request = installed_on_request?
      tab.write

      purge_backed_up_versioned_files

      puts summary
      end_time = Time.now
      Homebrew.messages.package_installed(@cask.token, end_time - start_time)
      completed = true
    rescue => e
      begin
        restore_backup
      ensure
        purge_staged_download
      end
      raise e
    ensure
      @cask.cleanup_temp(retain: !completed)
    end

    sig { void }
    def check_deprecate_disable
      deprecate_disable_type = DeprecateDisable.type(@cask)
      return if deprecate_disable_type.nil?

      message = DeprecateDisable.message(@cask).to_s
      message_full = "#{@cask.token} has been #{message}"

      case deprecate_disable_type
      when :deprecated
        opoo message_full
      when :disabled
        GitHub::Actions.puts_annotation_if_env_set!(:error, message)
        raise CaskCannotBeInstalledError.new(@cask, message)
      end
    end

    # Installed casks to remove before exercising this cask in CI.
    sig { returns(T::Array[String]) }
    def installed_conflicts
      @cask.conflicts_with&.dig(:cask).to_a.select { |token| installed_cask_conflict(token) }
    end

    sig { void }
    def check_conflicts
      @cask.conflicts_with&.dig(:cask).to_a.each do |token|
        conflict = installed_cask_conflict(token)
        raise CaskConflictError.new(@cask, conflict) if conflict
      end
    end

    sig { void }
    def uninstall_existing_cask
      return unless @cask.installed?

      # Always force uninstallation, ignore method parameter
      cask_installer = Installer.new(@cask, verbose: verbose?, force: true, upgrade: upgrade?, reinstall: true)
      zap? ? cask_installer.zap : cask_installer.uninstall(successor: @cask)
    end

    sig { returns(String) }
    def summary
      s = +""
      s << "#{Homebrew::EnvConfig.install_badge}  " unless Homebrew::EnvConfig.no_emoji?
      action = upgrade? ? "upgraded" : "installed"
      s << "#{@cask} was successfully #{action}!"
      s.freeze
    end

    sig { returns(Download) }
    def downloader
      return @downloader if @downloader

      downloader = (if @cask.loaded_from_internal_api?
                      Homebrew::API::CaskDownload.download(
                        token:       @cask.token,
                        cask_struct: Homebrew::API::Internal.cask_struct(@cask.token),
                        languages:   @cask.config.languages,
                        require_sha: require_sha?,
                      )
      end) || Download.new(@cask, require_sha: require_sha?)
      @downloader = T.let(downloader, T.nilable(Download))
      downloader
    end

    sig { params(quiet: T.nilable(T::Boolean), timeout: T.nilable(T.any(Integer, Float))).returns(Pathname) }
    def download(quiet: nil, timeout: nil)
      # Store cask download path in cask to prevent multiple downloads in a row when checking if it's outdated
      @cask.download ||= downloader.fetch(quiet:, verify_download_integrity: @verify_download_integrity,
                                          timeout:)
    end

    # Run the installation checks before downloading a cask outside the shared queue.
    sig { void }
    def download_with_checks
      prelude
      download
    end

    sig { returns(UnpackStrategy) }
    def primary_container
      download(quiet: true) if @cask.download.nil?

      downloader.primary_container
    end

    sig { returns(ArtifactSet) }
    def artifacts
      @default_uninstall_artifacts || @cask.artifacts
    end

    sig { params(to: Pathname).void }
    def extract_primary_container(to: @cask.staged_path)
      download(quiet: true) if @cask.download.nil?

      downloader.extract_primary_container(to:, verbose: verbose?)
    end

    sig { params(target_dir: T.nilable(Pathname)).void }
    def process_rename_operations(target_dir: nil)
      downloader.process_rename_operations(target_dir: target_dir || @cask.staged_path)
    end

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
      save_download_sha if @cask.version.latest?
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

    sig { void }
    def check_requirements
      check_stanza_os_requirements
      check_supported_system
      check_macos_requirements
      check_arch_requirements

      return if (artifact = @cask.artifacts.find(&:requires_sudo?)).nil? || SystemCommand.sudo_available?

      raise CaskError, "#{@cask}: The #{artifact.class.dsl_key} artifact requires sudo, " \
                       "but sudo is unavailable or HOMEBREW_NO_SUDO is set."
    end

    sig { void }
    def check_stanza_os_requirements
      return if @cask.supports_macos?

      raise CaskError, "#{@cask}: This cask requires Linux."
    end

    sig { void }
    def check_supported_system
      # API data without an installable artifact means this system is unsupported.
      # Source loads keep working for unaudited casks, e.g. naked containers.
      return unless @cask.loaded_from_api?
      return if @cask.installable_artifact?

      os_name = Homebrew::SimulateSystem.simulating_or_running_on_macos? ? "macOS" : "Linux"
      raise CaskError, "#{@cask}: This cask is not available on #{os_name}."
    end

    sig { void }
    def check_macos_requirements
      macos_requirement = [@cask.depends_on.macos, @cask.depends_on.maximum_macos].compact.find { !it.satisfied? }
      return unless macos_requirement

      raise CaskError, "#{@cask}: #{macos_requirement.message(type: :cask)}"
    end

    sig { void }
    def check_arch_requirements
      return if @cask.depends_on.arch.nil?

      @current_arch = T.let(@current_arch, T.nilable(T::Hash[Symbol, T.nilable(T.any(Symbol, Integer))]))
      @current_arch ||= { type: Hardware::CPU.type, bits: Hardware::CPU.bits }
      return if @cask.depends_on.arch.any? do |arch|
        arch[:type] == @current_arch[:type] &&
        Array(arch[:bits]).include?(@current_arch[:bits])
      end

      architectures = @cask.depends_on.arch.join(", ")
      raise CaskError,
            "#{@cask}: This cask depends on hardware architecture being one of " \
            "[#{architectures}], but you are running #{@current_arch}."
    end

    sig { returns(T::Array[T.any(Formula, ::Cask::Cask)]) }
    def cask_and_formula_dependencies
      return @cask_and_formula_dependencies if @cask_and_formula_dependencies

      graph = ::Utils::TopologicalHash.graph_package_dependencies(@cask)

      raise CaskSelfReferencingDependencyError, @cask.token if graph.fetch(@cask).include?(@cask)

      pc = primary_container
      raise "unexpected nil primary_container" unless pc

      ::Utils::TopologicalHash.graph_package_dependencies(pc.dependencies, graph)

      @cask_and_formula_dependencies = graph.tsort_with_cycles do |cycles|
        cyclic_dependencies = cycles.sort_by(&:count).fetch(-1) - [@cask]
        raise CaskCyclicDependencyError.new(@cask.token, ::Utils::Text.to_sentence(cyclic_dependencies))
      end - [@cask]
    end

    sig { returns(T::Array[T.any(Formula, ::Cask::Cask)]) }
    def missing_cask_and_formula_dependencies
      cask_and_formula_dependencies.reject do |cask_or_formula|
        case cask_or_formula
        when Formula
          cask_or_formula.any_version_installed? && cask_or_formula.optlinked?
        when Cask
          cask_or_formula.installed?
        end
      end
    end

    sig { void }
    def enqueue_dependency_downloads
      return if download_failed? || !@top_level

      cask_installers, formula_installers = dependency_installers(defer_fetch: true)
      if cask_installers.any?
        Homebrew::Install.enqueue_cask_installers(cask_installers)
      end
      if formula_installers.any?
        @dependency_formula_installers = Homebrew::Install.enqueue_formulae(formula_installers,
                                                                            download_queue: @download_queue)
      end
      @dependencies_enqueued = true
    end

    sig { void }
    def satisfy_cask_and_formula_dependencies
      # Check before returning for dependency casks, as only they check the
      # formulae that their own containers need.
      forbidden_tap_check
      forbidden_cask_and_formula_check

      return unless @top_level

      formulae_and_casks = cask_and_formula_dependencies

      return if formulae_and_casks.empty?

      missing_formulae_and_casks = missing_cask_and_formula_dependencies

      if missing_formulae_and_casks.empty?
        puts "All dependencies satisfied."
        return
      end

      ohai "Installing dependencies: #{missing_formulae_and_casks.join(", ")}"
      if skip_cask_deps?
        missing_formulae_and_casks.grep(Cask).each do |dependency|
          opoo "`--skip-cask-deps` is set; skipping installation of #{dependency}."
        end
      end

      cask_installers, formula_installers = dependency_installers
      if (failed_installer = cask_installers.find(&:download_failed?))
        raise CaskError, "Dependency download failed for #{failed_installer.cask}."
      end

      cask_installers = cask_installers.select { |installer| missing_formulae_and_casks.include?(installer.cask) }
      formula_installers = formula_installers.select do |installer|
        missing_formulae_and_casks.include?(installer.formula)
      end
      if @dependencies_enqueued
        formula_installers = Homebrew::Install.reject_failed_downloads(formula_installers,
                                                                       download_queue: @download_queue)
        ::Utils::Analytics.report_installs(formulae: formula_installers, casks: cask_installers)
      else
        cask_installers.each(&:download_with_checks)
        ::Utils::Analytics.report_installs(casks: cask_installers)
      end
      cask_installers.each do |installer|
        installer.check_conflicts
        installer.install
      end

      return if formula_installers.empty?

      Homebrew::Install.perform_preinstall_checks_once
      formula_installers = Homebrew::Install.fetch_formulae(formula_installers) unless @dependencies_enqueued
      formula_installers.each do |formula_installer|
        next if formula_installer.formula.any_version_installed? && formula_installer.formula.optlinked?

        formula_installer.install
        formula_installer.finish
      end
    end

    sig {
      params(defer_fetch: T::Boolean)
        .returns([T::Array[Installer], T::Array[FormulaInstaller]])
    }
    def dependency_installers(defer_fetch: false)
      if @dependency_cask_installers && @dependency_formula_installers
        return [@dependency_cask_installers, @dependency_formula_installers]
      end

      cask_installers = T.let([], T::Array[Installer])
      formula_installers = T.let([], T::Array[FormulaInstaller])
      missing_cask_and_formula_dependencies.each do |cask_or_formula|
        if cask_or_formula.is_a?(Cask)
          next if skip_cask_deps?

          cask_installers << Installer.new(
            cask_or_formula,
            adopt:                adopt?,
            binaries:             binaries?,
            force:                false,
            installed_on_request: false,
            top_level:            false,
            quiet:                quiet?,
            require_sha:          require_sha?,
            verbose:              verbose?,
            download_queue:       @download_queue,
            defer_fetch:,
          )
        else
          formula_installers << FormulaInstaller.new(
            cask_or_formula,
            **{
              show_header:          true,
              installed_on_request: false,
              verbose:              verbose?,
            }.compact,
          )
        end
      end

      @dependency_cask_installers = cask_installers
      @dependency_formula_installers = formula_installers
      [cask_installers, formula_installers]
    end

    sig { void }
    def record_caveats
      self.class.record_caveats(@cask)
    end

    sig { params(timestamp: T.any(Symbol, String)).returns(Pathname) }
    def metadata_subdir(timestamp: :now)
      @metadata_subdir ||= begin
        msd = @cask.metadata_subdir("Casks", timestamp:, create: true)
        raise "unexpected nil metadata_subdir" unless msd

        msd
      end
    end

    sig { params(timestamp: T.any(Symbol, String)).void }
    def save_caskfile(timestamp: :now)
      old_savedir = @cask.metadata_timestamped_path

      return if @cask.source.blank?

      directory = metadata_subdir(timestamp:)
      if @cask.uninstall_flight_blocks?
        (directory/"#{@cask.token}.rb").write @cask.source.to_s
      else
        (directory/"#{@cask.token}.json").write JSON.pretty_generate(@cask.to_installed_json_hash)
      end

      FileUtils.rm_r(old_savedir) if old_savedir
    end

    # Record an app's self-update without running any install or uninstall artifacts.
    sig { params(installed: Cask).void }
    def refresh_self_update(installed)
      caskfile = installed.sourcefile_path
      return if caskfile.nil? || cask.source.blank?
      return if Utils.path_occupied?(cask.staged_path) || Utils.path_occupied?(cask.metadata_versioned_path)

      return if installed.token != cask.token || !installed.staged_path.directory?
      return if installed.metadata_versioned_path != caskfile.dirname.dirname.dirname
      return if installed.url&.only_path != cask.url&.only_path

      install_artifacts = cask.artifacts_list(install_only: true)
      # Ruby flight blocks have no serialisable body to compare.
      return if install_artifacts.any? { |artifact| artifact.value?(nil) }
      return unless Caskroom.artifacts_equivalent?(installed.artifacts_list(install_only: true), install_artifacts)

      tab = cask.tab.dup
      return if tab.tap && tab.tap != cask.tap

      tab.installed_on_request = true unless tab.tabfile
      tab.update_caskfile(cask)
      previous_metadata = cask.metadata_versioned_path/".previous"
      links = T.let({}, T::Hash[Pathname, Pathname])
      ::Utils::Interrupts.ignore do
        installed.staged_path.rename(cask.staged_path)
        begin
          installed.artifacts.grep(Artifact::Symlinked).each do |artifact|
            target = artifact.target
            next unless target.symlink?

            link = target.readlink
            source = (target.dirname/link).cleanpath
            next if source != artifact.source || source.ascend.exclude?(installed.staged_path)

            links[target] = link
            FileUtils.ln_sf(cask.staged_path/source.relative_path_from(installed.staged_path), target)
          end
          save_caskfile(timestamp: caskfile.dirname.dirname.basename.to_s)
          installed.metadata_versioned_path.rename(previous_metadata.to_s)
          tab.write
        rescue
          Tab.clear_cache
          previous_metadata.rename(installed.metadata_versioned_path.to_s) if previous_metadata.exist?
          FileUtils.rm_rf(cask.metadata_versioned_path)
          cask.staged_path.rename(installed.staged_path)
          links.each { |target, link| FileUtils.ln_sf(link, target) }
          raise
        end
        FileUtils.rm_r(previous_metadata)
      end
    rescue => e
      ofail "Could not refresh the installed caskfile for #{cask.full_name}: #{e}"
    end

    sig { void }
    def save_config_file
      @cask.config_path.atomic_write(@cask.config.to_json)
    end

    sig { void }
    def save_download_sha
      return unless @cask.checksumable?

      @cask.download_sha_path.atomic_write(@cask.new_download_sha)
    end

    sig { params(successor: T.nilable(Cask), dry_run: T::Boolean).void }
    def uninstall(successor: nil, dry_run: false)
      if dry_run
        puts "Would uninstall Cask #{@cask}"
        return
      end

      completed = false
      load_installed_caskfile!
      oh1 "Uninstalling Cask #{Formatter.identifier(@cask)}"
      if !reinstall? && !upgrade? && @installed_uninstall_artifacts_missing && artifacts.empty?
        opoo <<~EOS
          No uninstall artifact metadata is available for Cask '#{@cask}'.
          Homebrew will remove its records, but files installed by the Cask may remain.
        EOS
      end
      uninstall_artifacts(clear: true, successor:)
      if !reinstall? && !upgrade?
        remove_tabfile
        remove_download_sha
        remove_config_file
      end
      purge_versioned_files
      purge_caskroom_path if force?
      completed = true
    ensure
      @cask.cleanup_temp(retain: !completed) if !dry_run && !reinstall? && !upgrade?
    end

    sig { void }
    def remove_tabfile
      tabfile = @cask.tab.tabfile
      FileUtils.rm_f tabfile if tabfile
      rmdir_if_possible(@cask.config_path.parent)
    end

    sig { void }
    def remove_config_file
      FileUtils.rm_f @cask.config_path
      rmdir_if_possible(@cask.config_path.parent)
    end

    sig { void }
    def remove_download_sha
      FileUtils.rm_f @cask.download_sha_path
      rmdir_if_possible(@cask.download_sha_path.parent)
    end

    sig { params(successor: T.nilable(Cask), quit: T::Boolean).void }
    def start_upgrade(successor:, quit: true)
      if OnSystem.os_condition_met?(:ventura, :or_newer)
        artifacts.grep(Artifact::App).each do |app|
          next if !app.target.directory? || app.target.symlink? || app.target.owned?

          Quarantine.check_app_management_permissions!(app: app.target, command: @command, action: "upgrade")
        end
      end
      uninstall_artifacts(successor:, quit:)
      backup
    end

    sig { void }
    def backup
      bp = backup_path
      raise "unexpected nil backup_path" unless bp

      bmp = backup_metadata_path
      raise "unexpected nil backup_metadata_path" unless bmp

      # The staged files may already be gone (e.g. an out-of-band cask update);
      # skip the rename rather than raising and aborting the upgrade.
      @cask.staged_path.rename bp.to_s if @cask.staged_path.exist?
      @cask.metadata_versioned_path.rename bmp.to_s if @cask.metadata_versioned_path.exist?
    end

    sig { void }
    def restore_backup
      bp = backup_path
      return unless bp

      bmp = backup_metadata_path
      return unless bmp

      return if !bp.directory? || !bmp.directory?

      FileUtils.rm_r(@cask.staged_path) if @cask.staged_path.exist?
      FileUtils.rm_r(@cask.metadata_versioned_path) if @cask.metadata_versioned_path.exist?

      bp.rename @cask.staged_path.to_s
      bmp.rename @cask.metadata_versioned_path.to_s
    end

    sig { params(predecessor: Cask).void }
    def revert_upgrade(predecessor:)
      opoo "Reverting upgrade for Cask #{@cask}"
      restore_backup
      install_artifacts(predecessor:, keep_on_failure: true)
    end

    sig { void }
    def finalize_upgrade
      ohai "Purging files for version #{@cask.version} of Cask #{@cask}"

      purge_backed_up_versioned_files

      puts summary
    end

    sig {
      params(clear: T::Boolean, successor: T.nilable(Cask), quit: T::Boolean, zap_stanzas: T::Array[Artifact::Zap])
        .void
    }
    def uninstall_artifacts(clear: false, successor: nil, quit: true, zap_stanzas: [])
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

    sig { params(dry_run: T::Boolean).void }
    def zap(dry_run: false)
      if dry_run
        puts "Would uninstall Cask #{@cask}"
        return
      end

      completed = false
      load_installed_caskfile!
      oh1 "Zapping Cask #{Formatter.identifier(@cask)}"
      zap_stanzas = @cask.artifacts.grep(Artifact::Zap)
      opoo "No zap stanza present for Cask '#{@cask}'" if zap_stanzas.empty?
      uninstall_artifacts(clear: true, zap_stanzas:)
      ohai "Removing all staged versions of Cask '#{@cask}'"
      purge_caskroom_path
      completed = true
    ensure
      @cask.cleanup_temp(retain: !completed) if !dry_run && !reinstall? && !upgrade?
    end

    sig { returns(T.nilable(Pathname)) }
    def backup_path
      return if @cask.staged_path.nil?

      Pathname("#{@cask.staged_path}.upgrading")
    end

    sig { returns(T.nilable(Pathname)) }
    def backup_metadata_path
      return if @cask.metadata_versioned_path.nil?

      Pathname("#{@cask.metadata_versioned_path}.upgrading")
    end

    sig { params(path: Pathname).void }
    def gain_permissions_remove(path)
      Utils.gain_permissions_remove(path, command: @command)
    end

    sig { void }
    def purge_backed_up_versioned_files
      # versioned staged distribution
      backup = backup_path
      gain_permissions_remove(backup) if backup&.exist?

      # Cask metadata
      bmp = backup_metadata_path
      return unless bmp&.directory?

      bmp.children.each do |subdir|
        gain_permissions_remove(subdir)
      end
      rmdir_if_possible(bmp)
    end

    sig { void }
    def purge_staged_download
      downloader.purge_staged_from_download_queue(command: @command) if @defer_fetch
    rescue => e
      opoo "Removing the pre-staged download of #{@cask.token} also failed: #{e.message}"
    end

    sig { void }
    def purge_versioned_files
      ohai "Purging files for version #{@cask.version} of Cask #{@cask}"

      # versioned staged distribution
      gain_permissions_remove(@cask.staged_path) if @cask.staged_path&.exist?

      # Cask metadata
      if @cask.metadata_versioned_path.directory?
        @cask.metadata_versioned_path.children.each do |subdir|
          gain_permissions_remove(subdir)
        end

        rmdir_if_possible(@cask.metadata_versioned_path)
      end
      rmdir_if_possible(@cask.metadata_main_container_path) unless upgrade?

      # toplevel staged distribution
      rmdir_if_possible(@cask.caskroom_path) unless upgrade?

      remove_broken_caskroom_symlinks
    end

    sig { void }
    def purge_caskroom_path
      odebug "Purging all staged versions of Cask #{@cask}"
      gain_permissions_remove(@cask.caskroom_path)
      remove_broken_caskroom_symlinks
    end

    sig { params(cask_only: T::Boolean).void }
    def forbidden_tap_check(cask_only: false)
      return if Tap.allowed_taps.blank? && Tap.forbidden_taps.blank?

      owner = Homebrew::EnvConfig.forbidden_owner
      owner_contact = if (contact = Homebrew::EnvConfig.forbidden_owner_contact.presence)
        "\n#{contact}"
      end

      # Check the cask itself before its dependencies, since dependency resolution
      # for casks triggers a download via `primary_container`.
      cask_tap = @cask.tap
      if cask_tap.present? && (!cask_tap.allowed_by_env? || cask_tap.forbidden_by_env?)
        cask_error_message = "The installation of #{@cask.full_name} has the tap #{cask_tap}\n" \
                             "but #{owner} "
        cask_error_message << "has not allowed this tap in `$HOMEBREW_ALLOWED_TAPS`" unless cask_tap.allowed_by_env?
        cask_error_message << " and\n" if !cask_tap.allowed_by_env? && cask_tap.forbidden_by_env?
        cask_error_message << "has forbidden this tap in `$HOMEBREW_FORBIDDEN_TAPS`" if cask_tap.forbidden_by_env?
        cask_error_message << ".#{owner_contact}"

        raise CaskCannotBeInstalledError.new(@cask, cask_error_message)
      end

      return if cask_only || skip_cask_deps?

      cask_and_formula_dependencies.each do |cask_or_formula|
        dep_tap = cask_or_formula.tap
        next if dep_tap.blank? || (dep_tap.allowed_by_env? && !dep_tap.forbidden_by_env?)

        dep_full_name = cask_or_formula.full_name
        error_message = "The installation of #{@cask} has a dependency #{dep_full_name}\n" \
                        "from the #{dep_tap} tap but #{owner} "
        error_message << "has not allowed this tap in `$HOMEBREW_ALLOWED_TAPS`" unless dep_tap.allowed_by_env?
        error_message << " and\n" if !dep_tap.allowed_by_env? && dep_tap.forbidden_by_env?
        error_message << "has forbidden this tap in `$HOMEBREW_FORBIDDEN_TAPS`" if dep_tap.forbidden_by_env?
        error_message << ".#{owner_contact}"

        raise CaskCannotBeInstalledError.new(@cask, error_message)
      end
    end

    sig { params(cask_only: T::Boolean).void }
    def forbidden_cask_and_formula_check(cask_only: false)
      forbid_casks = Homebrew::EnvConfig.forbid_casks?
      forbidden_formulae = Set.new(Homebrew::EnvConfig.forbidden_formulae.to_s.split)
      forbidden_casks = Set.new(Homebrew::EnvConfig.forbidden_casks.to_s.split)
      return if !forbid_casks && forbidden_formulae.blank? && forbidden_casks.blank?

      owner = Homebrew::EnvConfig.forbidden_owner
      owner_contact = if (contact = Homebrew::EnvConfig.forbidden_owner_contact.presence)
        "\n#{contact}"
      end

      cask_variable = if forbid_casks
        "HOMEBREW_FORBID_CASKS"
      elsif forbidden_casks.include?(@cask.token) || forbidden_casks.include?(@cask.full_name)
        "HOMEBREW_FORBIDDEN_CASKS"
      end

      if cask_variable
        raise CaskCannotBeInstalledError.new(@cask, <<~EOS
          forbidden for installation by #{owner} in `#{cask_variable}`.#{owner_contact}
        EOS
        )
      end

      return if cask_only || skip_cask_deps?

      cask_and_formula_dependencies.each do |dep_cask_or_formula|
        dep_name, dep_type, variable = if dep_cask_or_formula.is_a?(Cask) && forbidden_casks.present?
          dep_cask = dep_cask_or_formula
          env_variable = "HOMEBREW_FORBIDDEN_CASKS"
          dep_cask_name = if forbidden_casks.include?(dep_cask.token)
            dep_cask.token
          elsif forbidden_casks.include?(dep_cask.full_name)
            dep_cask.full_name
          end
          [dep_cask_name, "cask", env_variable]
        elsif dep_cask_or_formula.is_a?(Formula) && forbidden_formulae.present?
          dep_formula = dep_cask_or_formula
          formula_name = if forbidden_formulae.include?(dep_formula.name)
            dep_formula.name
          elsif dep_formula.tap.present? &&
                forbidden_formulae.include?(dep_formula.full_name)
            dep_formula.full_name
          end
          [formula_name, "formula", "HOMEBREW_FORBIDDEN_FORMULAE"]
        end
        next if dep_name.blank?

        raise CaskCannotBeInstalledError.new(@cask, <<~EOS
          has a dependency #{dep_name} but the
          #{dep_name} #{dep_type} was forbidden for installation by #{owner} in `#{variable}`.#{owner_contact}
        EOS
        )
      end
    end

    sig { void }
    def forbidden_cask_artifacts_check
      forbidden_artifacts = Set.new(Homebrew::EnvConfig.forbidden_cask_artifacts.to_s.split)
      return if forbidden_artifacts.blank?

      owner = Homebrew::EnvConfig.forbidden_owner
      owner_contact = if (contact = Homebrew::EnvConfig.forbidden_owner_contact.presence)
        "\n#{contact}"
      end

      artifacts.each do |artifact|
        artifact_type = artifact.class.name.to_s.split("::").last&.downcase
        next if artifact_type.nil?

        next unless forbidden_artifacts.include?(artifact_type)

        raise CaskCannotBeInstalledError.new(@cask, <<~EOS
          contains a '#{artifact_type}' artifact, which is forbidden for installation by #{owner} in `HOMEBREW_FORBIDDEN_CASK_ARTIFACTS`.#{owner_contact}
        EOS
        )
      end
    end

    sig { void }
    def prelude
      # A conflicting cask may have been installed since, e.g. earlier in the same command.
      return check_conflicts if @ran_prelude

      check_deprecate_disable
      check_conflicts
      check_requirements
      # Dependencies need the downloaded container, so they are checked after
      # downloading rather than downloading outside the download queue here.
      forbidden_tap_check(cask_only: true)
      forbidden_cask_and_formula_check(cask_only: true)
      forbidden_cask_artifacts_check

      @ran_prelude = true
    end

    sig { void }
    def enqueue_downloads
      prelude
      @download_queue.enqueue(downloader)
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
                **T.cast(args.last, T::Hash[T.any(Symbol, String), T.anything]).transform_keys(&:to_sym),
              )
            else
              dsl.public_send(dsl_key, *args)
            end
          end
        end
        @default_uninstall_artifacts ||= dsl.artifacts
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
      if previous_cask
        @cask.temp = previous_cask.temp
        previous_cask.temp = nil if !reinstall? && !upgrade? && !@cask.equal?(previous_cask)
      end
    end

    private

    sig { params(token: String).returns(T.nilable(Cask)) }
    def installed_cask_conflict(token)
      tap, = Tap.with_cask_token(token)
      return if tap && !tap.installed?

      if (installed_caskfile = Caskroom.cask_installed_caskfile(token))
        return Cask.new(CaskLoader.token_from_path(installed_caskfile))
      end

      conflict = CaskLoader.load(token)
      conflict if conflict.installed?
    rescue CaskUnavailableError, Homebrew::UntrustedTapError
      nil # Ignore conflicting Casks that are unavailable or untrusted.
    end

    # Remove Caskroom symlinks (e.g. from cask renames) that removing this cask's
    # directory has broken, whatever the symlink is named.
    sig { void }
    def remove_broken_caskroom_symlinks
      return unless Caskroom.path.directory?

      Caskroom.path.children.each do |link|
        next if !link.symlink? || link.exist?
        next if link.readlink.basename != @cask.caskroom_path.basename

        FileUtils.rm link
      end
    end

    sig { params(installed_caskfile: Pathname).returns(T::Boolean) }
    def installed_uninstall_artifacts_missing?(installed_caskfile)
      return false unless CaskLoader.installed_json_caskfile?(installed_caskfile)

      installed_json = CaskLoader.load_installed_json(installed_caskfile)
      return false if installed_json.nil? || installed_json.key?("artifacts")

      CaskLoader.load_installed_tab(@cask).uninstall_artifacts.blank?
    end
  end
end

require "extend/os/cask/installer"
