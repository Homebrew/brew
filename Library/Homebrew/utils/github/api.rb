# typed: strict
# frozen_string_literal: true

require "system_command"
require "uri"
require "utils/output"
require "utils/path"
require "utils/github/api/credentials"
require "utils/github/api/rest"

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

      meta = error_headers(headers)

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

    sig { params(headers: String).returns(T::Hash[String, String]) }
    private_class_method def self.error_headers(headers)
      meta = {}
      headers.lines.each do |l|
        key, _, value = l.delete(":").partition(" ")
        key = key.downcase.strip
        next if key.empty?

        meta[key] = value.strip
      end

      meta
    end
  end
end

require "extend/os/utils/github/api"
