# typed: strict
# frozen_string_literal: true

module Cask
  module CaskLoader
    # @api private
    # Resolve a name using its receipt's tap, with an installed-source fallback.
    T::Sig::WithoutRuntime.sig { params(ref: String, config: T.nilable(Config), warn: T::Boolean).returns(Cask) }
    def self.load_prefer_installed(ref, config: nil, warn: true)
      unless ::Utils::Path.valid_package_name?(ref)
        raise CaskUnavailableError.new(ref, "Invalid cask name.")
      end

      tap, token = Tap.with_cask_token(ref)
      token ||= ref
      installed_cask = Cask.new(token)
      installed_tap = begin
        load_installed_tab(installed_cask).tap
      rescue Tap::InvalidNameError
        nil
      end
      tap ||= installed_tap

      begin
        name = tap ? "#{tap}/#{token}" : token
        self.load(name, config:, warn:)
      rescue CaskUnreadableError
        raise
      rescue CaskUnavailableError
        raise if tap && tap != installed_tap

        installed_path = installed_cask.installed_caskfile
        raise unless installed_path

        load_from_installed_caskfile(installed_path, config:, warn:)
      end
    end

    # @api private
    # Load only the recorded installed source file, with optional API artifact recovery.
    T::Sig::WithoutRuntime.sig {
      params(path: Pathname, config: T.nilable(Config), warn: T::Boolean, api_fallback: T::Boolean)
        .returns(Cask)
    }
    def self.load_from_installed_caskfile(path, config: nil, warn: true, api_fallback: true)
      token = token_from_path(path)
      installed_path = Cask.new(token).installed_caskfile
      if installed_path.nil? || path.expand_path != installed_path.expand_path
        raise CaskUnavailableError.new(token, "Not the installed cask metadata file.")
      end

      FromInstalledPathLoader.new(path, api_fallback:).load(config:)
    end

    sig { params(path: Pathname).returns(String) }
    def self.token_from_path(path)
      path.basename(path.extname).basename(".internal").to_s
    end

    # Legacy `.internal.json` files contain full API data rather than the compact installed JSON format.
    sig { params(path: Pathname).returns(T::Boolean) }
    def self.installed_json_caskfile?(path)
      path.extname == ".json" && !path.basename.to_s.end_with?(".internal.json")
    end

    sig { params(path: Pathname).returns(T.nilable(T::Hash[String, T.untyped])) }
    def self.load_installed_json(path)
      return unless installed_json_caskfile?(path)

      json = JSON.parse(path.read)
      json if json.is_a?(Hash)
    rescue JSON::ParserError
      nil
    end

    sig { params(cask_or_token: T.any(Cask, String)).returns(Tab) }
    def self.load_installed_tab(cask_or_token)
      cask = if cask_or_token.is_a?(Cask)
        cask_or_token
      else
        Cask.new(cask_or_token)
      end
      cask.tab
    rescue JSON::ParserError, NoMethodError, TypeError
      Tab.empty
    end
  end
end
