# typed: strict
# frozen_string_literal: true

require "system_command"
require "uri"
require "utils/path"
require "version"
require "utils/git/config"
require "utils/git/history"

module Utils
  # Helper functions for querying Git information.
  #
  # @see GitRepository
  module Git
    extend SystemCommand::Mixin

    @version = T.let(nil, T.nilable(Version))

    sig { returns(T::Boolean) }
    def self.available?
      !version.null?
    end

    sig { returns(T::Hash[String, String]) }
    def self.no_global_config_env
      { "GIT_CONFIG_GLOBAL" => no_global_config_file }
    end

    sig { returns(String) }
    def self.no_global_config_file
      File::NULL
    end

    sig { returns(Version) }
    def self.version
      @version ||= begin
        stdout, _, status = system_command(git, args: ["--version"], env: no_global_config_env,
                                                verbose: false, print_stderr: false).to_a
        version_str = stdout.chomp[/git version (\d+(?:\.\d+)*)/, 1] if status.success?
        if version_str
          Version.new(version_str)
        else
          require "utils/tool"
          Utils::Tool.invalidate_cache(:git)
          Version::NULL
        end
      end
    end

    sig { returns(T.nilable(String)) }
    def self.path
      return unless available?
      return @path if defined?(@path)

      resolved_path = Utils.popen_read(git, "--homebrew=print-path").chomp.presence
      @path = T.let(resolved_path, T.nilable(String))
    end

    sig { returns(Pathname) }
    def self.git
      @git ||= T.let(HOMEBREW_SHIMS_PATH/"shared/git", T.nilable(Pathname))
    end

    sig { params(url: String).returns(T::Boolean) }
    def self.remote_exists?(url)
      return true unless available?

      SystemCommand.quiet_system "git", "ls-remote", "--end-of-options", url
    end

    # Return the remote URI when it uses GitHub's HTTPS endpoint.
    sig { params(remote: String).returns(T.nilable(URI::HTTPS)) }
    def self.github_https_uri(remote)
      uri = URI.parse(remote)
      uri if uri.is_a?(URI::HTTPS) && uri.host == "github.com" && uri.port == URI::HTTPS::DEFAULT_PORT
    rescue URI::InvalidURIError
      nil
    end

    sig { void }
    def self.clear_available_cache
      @version = nil
      remove_instance_variable(:@path) if defined?(@path)
      remove_instance_variable(:@git) if defined?(@git)
    end

    sig { void }
    def self.ensure_installed!
      return if available?

      # Keep Git bootstrapping in sync with cmd/update.sh.
      if CoreTap.instance.installed? || !Homebrew::EnvConfig.no_install_from_api?
        begin
          # Otherwise `git` will be installed from source in tests that need it. This is slow
          # and will also likely fail due to `OS::Linux` and `OS::Mac` being undefined.
          raise "Refusing to install Git on a generic OS." if ENV["HOMEBREW_TEST_GENERIC_OS"]

          require "formula"
          Formula["git"].ensure_installed!
          ENV["HOMEBREW_GIT"] = (HOMEBREW_PREFIX/"opt/git/bin/git").to_s
          clear_available_cache
        rescue
          raise "Git is unavailable"
        end
      end

      raise "Git is unavailable" unless available?
    end

    # Special case of `git cherry-pick` that permits non-verbose output and
    # optional resolution on merge conflict.
    sig { params(repo: T.any(Pathname, String), args: String, resolve: T::Boolean, verbose: T::Boolean).returns(String) }
    def self.cherry_pick!(repo, *args, resolve: false, verbose: false)
      cmd = [git.to_s, "-C", repo, "cherry-pick"] + args
      output = Utils.popen_read(args: cmd, err: :out)
      if $CHILD_STATUS.success?
        puts output if verbose
        output
      else
        system git.to_s, "-C", repo.to_s, "cherry-pick", "--abort" unless resolve
        raise ErrorDuringExecution.new(cmd, status: $CHILD_STATUS, output: [[:stdout, output]])
      end
    end

    sig { returns(T::Boolean) }
    def self.supports_partial_clone_sparse_checkout?
      # There is some support for partial clones prior to 2.20, but we avoid using it
      # due to performance issues
      version >= Version.new("2.20.0")
    end
  end
end
