# typed: strict
# frozen_string_literal: true

module Cask
  class Cask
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
      candidates = [token, *own_old_tokens].filter_map { |name| Caskroom.cask_installed_caskfile(name) }
      candidates.find { |path| !installed_name_from_other_tap(path) } || candidates.first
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
      caskfile = installed_caskfile
      return if caskfile.nil? || (from_tap && installed_name_from_other_tap(caskfile))

      # <caskroom_path>/.metadata/<version>/<timestamp>/Casks/<token>.{rb,json} -> <version>
      caskfile.dirname.dirname.dirname.basename.to_s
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
