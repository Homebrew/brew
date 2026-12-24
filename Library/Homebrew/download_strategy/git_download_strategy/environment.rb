# typed: strict
# frozen_string_literal: true

class GitDownloadStrategy
  sig { returns(T::Array[String]) }
  def clone_args
    # Fetch submodules separately without the top-level token, even when Git configuration enables recursion.
    args = ["clone", NO_RECURSE_SUBMODULES]

    case @ref_type
    when :branch, :tag
      args << "--branch" << @ref
    end

    # Check out in a separate command so checkout filters and hooks run without the top-level token.
    args << "--no-checkout"
    args << "--filter=blob:none" if partial_clone_sparse_checkout?

    args << "--config" << "advice.detachedHead=false" # Silences “detached head” warning.
    args << "--config" << "core.fsmonitor=false" # Prevent `fsmonitor` from watching this repository.
    args << "--end-of-options" << @url << cached_location.to_s
  end

  # Capture non-interactive Git output using the download environment and permissions.
  sig {
    params(sandbox: Sandbox, args: String, timeout: T.nilable(T.any(Float, Integer)))
      .returns(SystemCommand::Result)
  }
  def self.sandboxed_git(sandbox, *args, timeout: nil)
    require "utils/git"

    sandbox.capture(
      "/usr/bin/env",
      args: [*sandboxed_env.map { |key, value| "#{key}=#{value}" }, Utils::Git.git, *args],
      timeout:, must_succeed: false, print_stderr: false, debug: false, verbose: false
    )
  end

  # Preserve user configuration, helper executables and SSH agents during downloads.
  sig { returns(T::Hash[String, String]) }
  def self.sandboxed_env
    {
      "GIT_TERMINAL_PROMPT" => "0",
      "HOME"                => Dir.home(ENV.fetch("USER")),
      "PATH"                => PATH.new(ENV.fetch("PATH"), ORIGINAL_PATHS).to_s,
      "SSH_ASKPASS"         => "/usr/bin/false",
      "SSH_ASKPASS_REQUIRE" => "force",
    }.merge(ENV.slice("SSH_AUTH_SOCK"))
  end

  private

  sig { override.returns(Symbol) }
  def fetch_home_read_exception = :git

  # Read user Git config so credential helpers work for private downloads,
  # but never block on an interactive credential prompt.
  sig { override.params(credential_lookup: T::Boolean).returns(T::Hash[String, String]) }
  def env(credential_lookup: false)
    { "GIT_TERMINAL_PROMPT" => "0" }.tap do |env|
      env.merge!(self.class.sandboxed_env) if fetching? && Sandbox.isolate_operation?
      next if !fetching? || !credential_lookup || !(gh = which("gh", ORIGINAL_PATHS))

      token = Homebrew::EnvConfig.github_api_token
      cli_token_lookup = Sandbox.isolate_operation? &&
                         [GitDownloadStrategy, GitHubGitDownloadStrategy].include?(self.class)
      next if token.nil? && !cli_token_lookup

      env["PATH"] ||= PATH.new(ENV.fetch("PATH"), ORIGINAL_PATHS).to_s
      # Resolve rewrites and helpers with the same configuration Git will use.
      git_options = { env:, chdir: cached_location.directory? ? cached_location : HOMEBREW_CACHE,
                      print_stderr: false }
      remote = system_command("git", args: ["ls-remote", "--get-url", "--", url], **git_options)
      next if !remote.success? || !remote.stdout.start_with?("https://", "http://")

      helpers = system_command("git", args: ["config", "--get-urlmatch", "credential.helper", remote.stdout.chomp],
                                      **git_options)
      next if !helpers.success? || helpers.stdout.lines.last&.strip.blank?

      env["GH_TOKEN"] = token if token

      remote_uri = URI.parse(remote.stdout.chomp)
      next if !cli_token_lookup || !remote_uri.is_a?(URI::HTTPS) || remote_uri.port != URI::HTTPS::DEFAULT_PORT

      host = remote_uri.host.to_s.downcase
      # `gh` looks up its default host when given an empty one.
      next if host.empty?

      # `gh` reads `GH_TOKEN` for these hosts and `GH_ENTERPRISE_TOKEN` for GitHub Enterprise Server hosts.
      github_host = host == "github.com" || host.end_with?(".github.com", ".ghe.com")
      # An explicit token is usually for `github.com`, so a `ghe.com` tenant's own `gh` token wins.
      next if token && github_host && !host.end_with?(".ghe.com")

      credential_timeout = 10
      next unless (cli_token = GitHub::API.github_cli_token(executable: gh, hostname: host,
                                                            timeout: credential_timeout))

      # `gh` offers `GH_ENTERPRISE_TOKEN` to any host Git asks about during the command, not only this one.
      env[github_host ? "GH_TOKEN" : "GH_ENTERPRISE_TOKEN"] = cli_token
    rescue URI::InvalidURIError, Timeout::Error
      nil
    end
  end

  # Local, read-only repository inspections (`git --git-dir … rev-parse`/`show`)
  # can run while staging inside the sandbox, where reading the user's global Git
  # config is denied and makes Git exit. Null it here, unlike the download-time
  # commands that read it for credential helpers.
  sig { returns(T::Hash[String, String]) }
  def local_git_env
    require "utils/git"
    env.merge(Utils::Git.no_global_config_env)
  end

  sig { params(args: T::Array[String], timeout: T.nilable(Time)).returns(SystemCommand::Result) }
  def git_download_command!(args:, timeout: nil)
    download_env = env(credential_lookup: true)
    # Keep Git on the host the enterprise token was retrieved for, as `gh` offers it to any other.
    no_redirects = (["-c", "http.followRedirects=false"] if download_env.key?("GH_ENTERPRISE_TOKEN"))
    system_command!("git", args: [*no_redirects, *args], chdir: (cached_location if args.first != "clone"),
                          timeout: Utils::Timer.remaining(timeout), env: download_env,
                          secrets: download_env.values_at("GH_TOKEN", "GH_ENTERPRISE_TOKEN").compact,
                          **command_output_options)
  end
end
