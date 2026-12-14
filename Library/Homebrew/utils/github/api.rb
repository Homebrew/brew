# typed: strict
# frozen_string_literal: true

require "system_command"
require "uri"
require "utils/output"
require "utils/path"

module GitHub
  sig { params(scopes: T::Array[String]).returns(String) }
  def self.pat_blurb(scopes = ALL_SCOPES)
    require "utils/formatter"
    require "utils/shell"
    token_url = "https://github.com/settings/tokens/new?scopes=#{scopes.join(",")}&description=Homebrew"
    <<~EOS
      Create a GitHub personal access token:
        #{Formatter.url(token_url)}
      #{Utils::Shell.set_variable_in_profile("HOMEBREW_GITHUB_API_TOKEN", "your_token_here")}
    EOS
  end

  API_URL = "https://api.github.com"
  API_MAX_PAGES = 50
  private_constant :API_MAX_PAGES
  API_MAX_ITEMS = 5000
  private_constant :API_MAX_ITEMS
  PAGINATE_RETRY_COUNT = 3
  private_constant :PAGINATE_RETRY_COUNT

  CREATE_GIST_SCOPES = ["gist"].freeze
  CREATE_ISSUE_FORK_OR_PR_SCOPES = ["repo"].freeze
  CREATE_WORKFLOW_SCOPES = ["workflow"].freeze
  all_scopes = (CREATE_GIST_SCOPES + CREATE_ISSUE_FORK_OR_PR_SCOPES + CREATE_WORKFLOW_SCOPES)
  ALL_SCOPES = T.let(all_scopes.freeze, T::Array[String])
  private_constant :ALL_SCOPES
  GITHUB_ACCESS_TOKEN_REGEX = %r{
    ^(?:
      [a-f0-9]{40}                       | # legacy 40-char hex PAT
      (?:gh[pour]|github_pat)_\w{36,251} | # PAT / OAuth / user / refresh tokens
      ghs_[A-Za-z0-9.\-_]{36,}             # GitHub App installation token
    )$
  }x
  private_constant :GITHUB_ACCESS_TOKEN_REGEX

  # Helper functions for accessing the GitHub API.
  #
  # @api internal
  module API
    extend SystemCommand::Mixin
    extend Utils::Output::Mixin

    @credentials_error_message = T.let(nil, T.nilable(String))

    # Generic API error.
    class Error < RuntimeError
      include Utils::Output::Mixin

      sig { params(message: T.nilable(String), github_message: T.nilable(String)).void }
      def initialize(message = nil, github_message = nil)
        @github_message = github_message
        super(message)
      end
    end

    # Error when the Git repository to be queried is empty.
    class GitRepositoryIsEmptyError < Error
      sig { params(github_message: String).void }
      def initialize(github_message)
        super(nil, github_message)
      end
    end

    # Error when the requested URL is not found.
    class HTTPNotFoundError < Error
      sig { params(github_message: String).void }
      def initialize(github_message)
        super(nil, github_message)
      end
    end

    # Error when the API rate limit is exceeded.
    class RateLimitExceededError < Error
      sig { params(github_message: String, reset: Integer, resource: String, limit: T.nilable(Integer)).void }
      def initialize(github_message, reset:, resource:, limit:)
        @reset = reset
        @resource = resource
        new_pat_message = ", or:\n#{GitHub.pat_blurb}" if API.credentials.blank?
        limit_note = limit ? " (#{limit} limit)" : ""
        message = <<~EOS
          GitHub API Error: #{github_message}
          Rate limit exceeded for #{resource} resource#{limit_note}.
          Try again in #{pretty_ratelimit_reset}#{new_pat_message}
        EOS
        super(message, github_message)
      end

      sig { returns(Integer) }
      attr_reader :reset

      sig { returns(String) }
      attr_reader :resource

      sig { returns(String) }
      def pretty_ratelimit_reset
        pretty_duration(Time.at(@reset) - Time.now)
      end
    end

    GITHUB_IP_ALLOWLIST_ERROR = Regexp.new(
      "Although you appear to have the correct authorization credentials, " \
      "the `.+` organization has an IP allow list enabled, " \
      "and your IP address is not permitted to access this resource",
    ).freeze

    NO_CREDENTIALS_MESSAGE = T.let(<<~MESSAGE.freeze, String)
      No GitHub credentials found in macOS Keychain, GitHub CLI or the environment.
      #{GitHub.pat_blurb}
    MESSAGE

    # Error when authentication fails.
    class AuthenticationFailedError < Error
      sig { params(credentials_type: Symbol, github_message: String).void }
      def initialize(credentials_type, github_message)
        message = "GitHub API Error: #{github_message}\n"
        message << case credentials_type
        when :github_cli_token
          <<~EOS
            Your GitHub CLI login session may be invalid.
            Refresh it with:
              gh auth login --hostname github.com
          EOS
        when :keychain_username_password
          <<~EOS
            The GitHub credentials in the macOS keychain may be invalid.
            Clear them with:
              printf "protocol=https\\nhost=github.com\\n" | git credential-osxkeychain erase
          EOS
        when :env_token
          require "utils/formatter"
          <<~EOS
            `$HOMEBREW_GITHUB_API_TOKEN` may be invalid or expired; check:
              #{Formatter.url("https://github.com/settings/tokens")}
          EOS
        when :none
          NO_CREDENTIALS_MESSAGE
        end
        super message.freeze, github_message
      end
    end

    # Error when the user has no GitHub API credentials set at all (macOS keychain, GitHub CLI or env var).
    class MissingAuthenticationError < Error
      sig { void }
      def initialize
        super NO_CREDENTIALS_MESSAGE
      end
    end

    # Error when the API returns a validation error.
    class ValidationFailedError < Error
      sig { params(github_message: String, errors: T::Array[String]).void }
      def initialize(github_message, errors)
        github_message = "#{github_message}: #{errors}" unless errors.empty?

        super(github_message, github_message)
      end
    end

    ERRORS = [
      AuthenticationFailedError,
      GitRepositoryIsEmptyError,
      HTTPNotFoundError,
      RateLimitExceededError,
      Error,
      JSON::ParserError,
    ].freeze

    # Sleeps until the rate limit from the given exception has reset.
    sig { params(exception: RateLimitExceededError, minimum: Integer).void }
    def self.sleep_for_rate_limit(exception, minimum: 1)
      sleep_seconds = [exception.reset - Time.now.to_i, minimum].max
      opoo "GitHub rate limit exceeded, sleeping for #{sleep_seconds} seconds..."
      sleep sleep_seconds
    end

    # Gets the token from the GitHub CLI for github.com.
    sig {
      params(executable: T.any(String, Pathname), timeout: T.nilable(T.any(Float, Integer)))
        .returns(T.nilable(String))
    }
    def self.github_cli_token(executable: "gh", timeout: nil)
      # Avoid `Formula["gh"].opt_bin` so this method works even with `HOMEBREW_DISABLE_LOAD_FORMULA`.
      gh_out, _, result = system_command(executable,
                                         args:         ["auth", "token", "--hostname", "github.com"],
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
          Your #{what} credentials do not have sufficient scope!
          Scopes required: #{needed_scopes}
          Scopes present:  #{credentials_scopes}
          #{github_permission_link}
        EOS
        onoe error_message
        error_message
      end
    end

    T::Sig::WithoutRuntime.sig {
      params(
        url:              T.any(String, URI::Generic),
        data:             T.nilable(T::Hash[Symbol, T.untyped]),
        data_binary_path: T.nilable(String),
        request_method:   T.nilable(Symbol),
        scopes:           T::Array[String],
        parse_json:       T::Boolean,
        return_headers:   T::Boolean,
        authenticated:    T::Boolean,
        _block:           T.nilable(T.proc.params(data: T::Hash[String, T.untyped]).returns(T.untyped)),
      ).returns(T.untyped)
    }
    def self.open_rest(url, data: nil, data_binary_path: nil, request_method: nil,
                       scopes: [].freeze, parse_json: true, return_headers: false, authenticated: true, &_block)
      # This is a no-op if the user is opting out of using the GitHub API.
      if Homebrew::EnvConfig.no_github_api?
        return yield({}) if block_given?

        return {}
      end

      require "utils/curl"
      args = ["--compressed", "--header", "Accept: application/vnd.github+json",
              *Utils::Curl.curl_http_code_write_out_args(prefix: "\n")]

      if authenticated
        token = credentials
        args += credentials_curl_args
      end
      args += ["--header", "X-GitHub-Api-Version:2022-11-28"]

      require "tempfile"
      data_tmpfile = nil
      if data
        begin
          data = JSON.pretty_generate data
          data_tmpfile = Tempfile.new("github_api_post", HOMEBREW_TEMP)
        rescue JSON::ParserError => e
          raise Error, "Failed to parse JSON request:\n#{e.message}\n#{data}", e.backtrace
        end
      end

      if data_binary_path.present?
        args += ["--data-binary", "@#{data_binary_path}"]
        args += ["--header", "Content-Type: application/gzip"]
      end

      headers_tmpfile = Tempfile.create("github_api_headers", HOMEBREW_TEMP)
      begin
        if data_tmpfile
          data_tmpfile.write data
          data_tmpfile.close
          args += ["--data", "@#{data_tmpfile.path}"]

          args += ["--request", request_method.to_s] if request_method
        end

        args += ["--dump-header", headers_tmpfile.path]

        require "utils/curl"
        result = Utils::Curl.curl_output("--location", url.to_s, *args, secrets: token ? [token] : [])
        output, _, http_code = result.stdout.rpartition("\n")
        output, _, http_code = output.rpartition("\n") if http_code == "000"
        headers = headers_tmpfile.read
      ensure
        if data_tmpfile
          data_tmpfile.close
          data_tmpfile.unlink
        end
        headers_tmpfile.close
        File.unlink(headers_tmpfile.path)
      end

      begin
        if !http_code.start_with?("2") || !result.status.success?
          raise_error(output, result.stderr, http_code, headers, scopes)
        end

        return if http_code == "204" # No Content

        output = JSON.parse output if parse_json
        if return_headers
          [output, headers]
        elsif block_given?
          yield output
        else
          output
        end
      rescue JSON::ParserError => e
        raise Error, "Failed to parse JSON response\n#{e.message}", e.backtrace
      end
    end

    sig { params(user: String, repo: String, branch: String).returns(T::Hash[String, T.untyped]) }
    def self.commit(user, repo, branch: "main")
      open_rest("#{API_URL}/repos/#{user}/#{repo}/commits/#{URI.encode_uri_component(branch)}", request_method: :GET)
    end

    T::Sig::WithoutRuntime.sig {
      params(
        url:                     T.any(String, URI::Generic),
        additional_query_params: T.nilable(String),
        per_page:                Integer,
        scopes:                  T::Array[String],
        _block:                  T.proc
                                  .params(result: T.untyped, page: Integer)
                                  .returns(T.untyped),
      ).void
    }
    def self.paginate_rest(url, additional_query_params: nil, per_page: 100, scopes: [].freeze, &_block)
      (1..API_MAX_PAGES).each do |page|
        retry_count = 1
        result = begin
          API.open_rest("#{url}?per_page=#{per_page}&page=#{page}&#{additional_query_params}", scopes:)
        rescue Error
          if retry_count < PAGINATE_RETRY_COUNT
            retry_count += 1
            retry
          end

          raise
        end
        break if result.blank?

        yield(result, page)
      end
    end

    sig {
      params(
        query:        String,
        variables:    T::Hash[Symbol, T.untyped],
        scopes:       T::Array[String],
        raise_errors: T::Boolean,
      ).returns(T.untyped)
    }
    def self.open_graphql(query, variables: {}, scopes: [].freeze, raise_errors: true)
      data = { query:, variables: }
      result = open_rest("#{API_URL}/graphql", scopes:, data:, request_method: :POST)

      if raise_errors
        raise Error, result["errors"].map { |e| e["message"] }.join("\n") if result["errors"].present?

        result["data"]
      else
        result
      end
    end

    sig {
      params(
        query:        String,
        variables:    T::Hash[Symbol, T.untyped],
        scopes:       T::Array[String],
        raise_errors: T::Boolean,
        _block:       T.proc.params(data: T::Hash[String, T.untyped]).returns(T.untyped),
      ).void
    }
    def self.paginate_graphql(query, variables: {}, scopes: [].freeze, raise_errors: true, &_block)
      result = API.open_graphql(query, variables:, scopes:, raise_errors:)

      has_next_page = T.let(true, T::Boolean)
      while has_next_page
        page_info = yield result
        has_next_page = page_info["hasNextPage"]
        if has_next_page
          variables[:after] = page_info["endCursor"]
          result = API.open_graphql(query, variables:, scopes:, raise_errors:)
        end
      end
    end

    sig {
      params(
        output:    String,
        errors:    String,
        http_code: String,
        headers:   String,
        scopes:    T::Array[String],
      ).void
    }
    def self.raise_error(output, errors, http_code, headers, scopes)
      json = begin
        JSON.parse(output)
      rescue
        nil
      end
      message = json&.[]("message") || "curl failed! #{errors}"

      meta = {}
      headers.lines.each do |l|
        key, _, value = l.delete(":").partition(" ")
        key = key.downcase.strip
        next if key.empty?

        meta[key] = value.strip
      end

      credentials_error_message(meta, scopes)

      case http_code
      when "401"
        raise AuthenticationFailedError.new(credentials_type, message)
      when "403", "429"
        if meta.fetch("x-ratelimit-remaining", 1).to_i <= 0
          reset = [meta.fetch("x-ratelimit-reset").to_i,
                   Time.now.to_i + meta.fetch("retry-after", 0).to_i].max
          resource = meta.fetch("x-ratelimit-resource")
          limit = meta.fetch("x-ratelimit-limit").to_i
          raise RateLimitExceededError.new(message, reset:, resource:, limit:)
        end

        if http_code == "429" || meta.key?("retry-after") || message.downcase.include?("secondary rate limit")
          reset = Time.now.to_i + [meta.fetch("retry-after", 60).to_i, 60].max
          raise RateLimitExceededError.new(message, reset:, resource: "secondary", limit: nil)
        end

        raise AuthenticationFailedError.new(credentials_type, message)
      when "404"
        raise MissingAuthenticationError if credentials_type == :none && scopes.present?

        raise HTTPNotFoundError, message
      when "409"
        raise GitRepositoryIsEmptyError, message if message.downcase.include? "git repository is empty"

        raise Error, message
      when "422"
        errors = json&.[]("errors") || []
        raise ValidationFailedError.new(message, errors)
      else
        raise Error, message
      end
    end
  end
end

require "extend/os/utils/github/api"
