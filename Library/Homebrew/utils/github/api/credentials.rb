# typed: strict
# frozen_string_literal: true

module GitHub
  module API
    # Gets the token from the GitHub CLI for a host, github.com by default.
    sig {
      params(executable: T.any(String, Pathname), hostname: String, timeout: T.nilable(T.any(Float, Integer)))
        .returns(T.nilable(String))
    }
    def self.github_cli_token(executable: "gh", hostname: "github.com", timeout: nil)
      # Avoid `Formula["gh"].opt_bin` so this method works even with `HOMEBREW_DISABLE_LOAD_FORMULA`.
      gh_out, _, result = system_command(executable,
                                         args:         ["auth", "token", "--hostname", hostname],
                                         env:          Utils::Path.formula_opt_bin_env("gh"),
                                         timeout:, print_stderr: false, debug: false, verbose: false).to_a
      return unless result.success?

      gh_out.chomp.presence
    end

    sig { returns(T::Boolean) }
    def self.keychain_available? = false

    # Gets the password field from `git-credential-osxkeychain` for github.com,
    # but only if that password looks like a GitHub access token.
    sig { returns(T.nilable(String)) }
    def self.keychain_username_password
      return unless keychain_available?

      git_credential_out, _, result = system_command("git",
                                                     args:         ["credential-osxkeychain", "get"],
                                                     input:        ["protocol=https\n", "host=github.com\n"],
                                                     print_stderr: false).to_a
      return unless result.success?

      git_credential_out.force_encoding("ASCII-8BIT")
      github_username = git_credential_out[/^username=(.+)/, 1]
      github_password = git_credential_out[/^password=(.+)/, 1]
      return unless github_username

      # Don't use passwords from the keychain unless they look like
      # GitHub access tokens:
      #   https://github.com/Homebrew/brew/issues/6862#issuecomment-572610344
      return unless GITHUB_ACCESS_TOKEN_REGEX.match?(github_password)

      github_password.presence
    end

    sig { returns(T.nilable(String)) }
    def self.credentials
      @credentials ||= T.let(nil, T.nilable(String))
      @credentials ||= Homebrew::EnvConfig.github_api_token.presence
      @credentials ||= github_cli_token
      @credentials ||= keychain_username_password
    end

    # `curl` arguments to authenticate a GitHub API request, if credentials are available.
    sig { returns(T::Array[String]) }
    def self.credentials_curl_args
      return [] if credentials.blank?

      ["--header", "Authorization: token #{credentials}"]
    end

    sig { returns(Symbol) }
    def self.credentials_type
      if Homebrew::EnvConfig.github_api_token.present?
        :env_token
      elsif github_cli_token.present?
        :github_cli_token
      elsif keychain_username_password.present?
        :keychain_username_password
      else
        :none
      end
    end

    CREDENTIAL_NAMES = T.let({
      env_token:                  "HOMEBREW_GITHUB_API_TOKEN",
      github_cli_token:           "GitHub CLI login",
      keychain_username_password: "macOS Keychain GitHub",
      none:                       "none",
    }.freeze, T::Hash[Symbol, String])

    # Given an API response from GitHub, warn the user if their credentials
    # have insufficient permissions.
    sig { params(response_headers: T::Hash[String, String], needed_scopes: T::Array[String]).void }
    def self.credentials_error_message(response_headers, needed_scopes)
      return if response_headers.empty?

      scopes = response_headers["x-accepted-oauth-scopes"].to_s.split(", ").presence
      needed_scopes = Set.new(scopes || needed_scopes)
      credentials_scopes = response_headers["x-oauth-scopes"]
      return if needed_scopes.subset?(Set.new(credentials_scopes.to_s.split(", ")))

      github_permission_link = GitHub.pat_blurb(needed_scopes.to_a)
      needed_scopes = needed_scopes.to_a.join(", ").presence || "none"
      credentials_scopes = "none" if credentials_scopes.blank?

      what = CREDENTIAL_NAMES.fetch(credentials_type)
      @credentials_error_message ||= begin
        error_message = <<~EOS
          Your #{what} credentials do not have sufficient scope.
          Scopes required: #{needed_scopes}
          Scopes present:  #{credentials_scopes}
          #{github_permission_link}
        EOS
        onoe error_message
        error_message
      end
    end
  end
end
