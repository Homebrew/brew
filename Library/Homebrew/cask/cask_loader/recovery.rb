# typed: strict
# frozen_string_literal: true

module Cask
  module CaskLoader
    sig {
      params(
        token:        String,
        artifacts:    T.nilable(T::Array[T::Hash[T.any(String, Symbol), T.anything]]),
        tap:          T.nilable(Tap),
        api_fallback: T::Boolean,
      ).returns(T::Array[T::Hash[T.any(String, Symbol), T.anything]])
    }
    def self.resolve_installed_artifacts(token, artifacts, tap: nil, api_fallback: true)
      artifacts = artifacts.presence
      return artifacts if artifacts
      return [] unless api_fallback

      begin
        cask = if tap && !tap.core_cask_tap?
          load("#{tap}/#{token}", warn: false)
        elsif (loader = FromAPILoader.try_new(token) || FromNameLoader.try_new(token, warn: false))
          loader.load(config: nil)
        end
        cask&.artifacts_list(uninstall_only: true) || []
      rescue CaskError, Homebrew::UntrustedTapError, MethodDeprecatedError, JSON::ParserError, KeyError,
             ErrorDuringExecution, SystemExit
        []
      end
    end

    sig {
      params(
        path:          Pathname,
        tab:           T.nilable(Tab),
        fallback_cask: T.nilable(Cask),
        config:        T.nilable(Config),
      ).returns(T.nilable(Cask))
    }
    def self.recover_from_installed_caskfile(path, tab: nil, fallback_cask: nil, config: nil)
      # Only installed metadata has the versioned path layout used to rebuild the cask below.
      return if path.dirname.basename.to_s != "Casks"

      # Read any usable receipt, while retaining the current cask as a fallback for missing receipt data.
      token = token_from_path(path)
      tab ||= load_installed_tab(fallback_cask || token)

      # Ruby uninstall flight blocks cannot be represented by installed JSON and must not be approximated.
      return if tab.uninstall_flight_blocks
      return if fallback_cask&.uninstall_flight_blocks?

      # Prefer exact receipt artifacts, then the current cask and finally the current source definition.
      artifacts = tab.uninstall_artifacts.presence
      artifacts ||= fallback_cask.artifacts_list(uninstall_only: true).presence if fallback_cask
      artifacts ||= resolve_installed_artifacts(token, nil, tap: tab.tap)

      # Rebuild the installed version from its metadata directory and retain current source path information.
      api_source = {
        "version"   => path.dirname.dirname.dirname.basename.to_s,
        "artifacts" => artifacts,
      }
      api_source["url_specs"] ||= fallback_cask.to_installed_json_hash["url_specs"] if fallback_cask

      # Prefer the installed JSON's source path because it belongs to the installed version.
      if (source_json = load_installed_json(path))
        source_url_specs = source_json["url_specs"]
        api_source["url_specs"] = source_url_specs if source_url_specs.is_a?(Hash)
      end

      # Load through the installed-JSON path so reconstructed artifacts have normal installed paths and behaviour.
      recovered_cask = FromAPILoader.new(
        token,
        from_json:               api_source,
        path:,
        from_installed_caskfile: true,
      ).load(config:)
      recovered_cask unless recovered_cask.uninstall_flight_blocks?
    rescue CaskInvalidError, CaskUnavailableError, MethodDeprecatedError, JSON::ParserError
      # Recovery is best effort; callers treat nil as an unavailable installed cask and use their existing fallback.
      nil
    end
  end
end
