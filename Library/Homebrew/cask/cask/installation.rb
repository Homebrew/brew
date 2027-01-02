# typed: strict
# frozen_string_literal: true

module Cask
  class Cask
    # Match unmanaged apps by destination. Only installation can compare the downloaded app.
    sig { params(installed: T::Array[Cask]).returns(T::Array[Cask]) }
    def self.adoptable(installed: Caskroom.casks)
      return [] unless Homebrew::SimulateSystem.simulating_or_running_on_macos?

      apps = unmanaged_apps(installed)
      return [] if apps.empty?

      casks_by_app(apps).filter_map do |target, casks|
        if casks.size > 1
          names = casks.map(&:full_name).sort.join(", ")
          opoo "Skipping #{target.basename} because it matches multiple casks: #{names}"
          next
        end

        cask = casks.fetch(0)
        app_artifacts = cask.artifacts.grep(Artifact::App)
        next if cask.installed? || !app_artifacts.one?
        next if cask.artifacts.any?(Artifact::Pkg) || cask.artifacts.any?(Artifact::Installer)

        app_source = app_artifacts.fetch(0).source
        next if cask.artifacts.grep(Artifact::Symlinked).any? do |artifact|
          next false if artifact.is_a?(Artifact::Binary) && !Homebrew::EnvConfig.cask_opts_binaries?

          # Adoption will symlink the staged app to the existing target before linking helpers.
          source = artifact.source
          source = target/source.relative_path_from(app_source) if source.ascend.include?(app_source)
          artifact.link_action(adopt: true, source:) == :conflict
        end

        cask
      end
    end

    sig { params(installed: T::Array[Cask]).returns(T::Array[Pathname]) }
    private_class_method def self.unmanaged_apps(installed)
      managed = installed.flat_map { |cask| cask.artifacts.grep(Artifact::App).map(&:target) }
      if HOMEBREW_PREFIX.to_s != Homebrew::DEFAULT_PREFIX
        links = Pathname(Homebrew::DEFAULT_PREFIX).glob("Caskroom/*/*/*.app")
        managed.concat(links.select(&:symlink?).map(&:readlink))
      end

      (Config.new.appdir.glob("*.app") - managed).select do |app|
        !app.symlink? && (app/"Contents/Info.plist").file? && !(app/"Contents/_MASReceipt/receipt").exist?
      end
    end

    sig { params(apps: T::Array[Pathname]).returns(T::Hash[Pathname, T::Array[Cask]]) }
    private_class_method def self.casks_by_app(apps)
      if CoreCaskTap.instance.use_api?
        core_tokens = Homebrew::API::Internal.cask_tokens_including(apps.map { |app| app.basename.to_s })
      end
      all(core_tokens: core_tokens || CoreCaskTap.instance.cask_tokens).each_with_object({}) do |cask, matches|
        next if cask.disabled? || cask.incompatible?

        cask.artifacts.grep(Artifact::App).each do |app|
          next unless apps.include?(app.target)
          next if app.move_action(adopt: true) != :adopt

          (matches[app.target] ||= []) << cask
        end
      end
    end

    sig { params(caskroom_path: Pathname).returns(T::Array[[String, String]]) }
    def timestamped_versions(caskroom_path: self.caskroom_path)
      pattern = metadata_timestamped_path(version: "*", timestamp: "*", caskroom_path:).to_s
      Pathname.glob(pattern)
              .map { |p| p.relative_path_from(p.parent.parent) }
              .map { |p| [p.dirname.to_s, p.basename.to_s] }
              .sort_by(&:last) # sort by timestamp
    end

    # Whether installation requires the user to run an installer manually.
    sig { returns(T::Boolean) }
    def manual_installer?
      artifacts.any? { |artifact| artifact.is_a?(Artifact::Installer) && artifact.manual_install }
    end

    # Install operations share a Caskroom directory by token. Queries can also check its receipt.
    sig { params(from_tap: T::Boolean).returns(T::Boolean) }
    def installed?(from_tap: false)
      caskfile = installed_caskfile
      return false unless caskfile&.exist?

      !from_tap || !installed_name_from_other_tap(caskfile)
    end

    sig { params(from_tap: T::Boolean).returns(T::Boolean) }
    def any_version_installed?(from_tap: false) = installed?(from_tap:)

    sig { returns(T.nilable(Time)) }
    def install_time
      # <caskroom_path>/.metadata/<version>/<timestamp>/Casks/<token>.{rb,json} -> <timestamp>
      caskfile = installed_caskfile
      Time.strptime(caskfile.dirname.dirname.basename.to_s, Metadata::TIMESTAMP_FORMAT) if caskfile
    end

    sig { returns(T.nilable(Pathname)) }
    def installed_caskfile
      Caskroom.cask_installed_caskfile(token, old_tokens: own_old_tokens)
    end

    sig { params(caskfile: T.nilable(Pathname)).returns(T.nilable(String)) }
    def installed_name_from_other_tap(caskfile = installed_caskfile ||
      Caskroom.cask_installed_caskfile(token, old_tokens:))
      return if caskfile.nil? || tap.nil?

      installed_token = CaskLoader.token_from_path(caskfile)
      CaskLoader.load_installed_tab(installed_token).other_tap_name(self, installed_token)
    end

    sig { params(from_tap: T::Boolean).returns(T.nilable(String)) }
    def installed_version(from_tap: false)
      return if from_tap && installed_name_from_other_tap

      # <caskroom_path>/.metadata/<version>/<timestamp>/Casks/<token>.{rb,json} -> <version>
      Caskroom.cask_installed_version(token, old_tokens: own_old_tokens)
    end

    sig { returns(T.nilable(String)) }
    def bundle_short_version
      bundle_version&.short_version
    end

    sig { returns(T.nilable(String)) }
    def bundle_long_version
      bundle_version&.version
    end

    sig { returns(Tab) }
    def tab
      Tab.for_cask(self)
    end

    sig { returns(Pathname) }
    def config_path
      metadata_main_container_path/"config.json"
    end

    sig { returns(Pathname) }
    def caskroom_path
      @caskroom_path ||= T.let(Caskroom.path.join(token), T.nilable(Pathname))
    end

    private

    sig { returns(T::Hash[String, T.nilable(T.any(String, Integer, T::Boolean))]) }
    def installation_info
      other_tap = installed_name_from_other_tap
      {
        "installed"            => (installed_version unless other_tap),
        "installed_time"       => (install_time&.to_i unless other_tap),
        "bundle_version"       => (bundle_long_version unless other_tap),
        "bundle_short_version" => (bundle_short_version unless other_tap),
        "pinned"               => !other_tap && pinned?,
        "pinned_version"       => (pinned_version unless other_tap),
        "outdated"             => !other_tap && outdated?,
      }
    end

    sig { returns(T.nilable(Homebrew::BundleVersion)) }
    def bundle_version
      return @bundle_version if @bundle_version

      bundle_version = if (bundle = artifacts.grep(Artifact::App).first&.target) &&
                          (plist = Pathname("#{bundle}/Contents/Info.plist")) && plist.exist? && plist.readable?
        Homebrew::BundleVersion.from_info_plist(plist)
      end
      @bundle_version = T.let(bundle_version, T.nilable(Homebrew::BundleVersion))
      bundle_version
    end
  end
end
