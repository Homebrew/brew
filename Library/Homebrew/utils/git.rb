# typed: strict
# frozen_string_literal: true

require "system_command"
require "uri"
require "utils/path"
require "version"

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

    sig {
      params(repo: T.any(Pathname, String), file: T.any(Pathname, String),
             before_commit: T.nilable(String)).returns(String)
    }
    def self.last_revision_commit_of_file(repo, file, before_commit: nil)
      args = if before_commit.nil?
        ["--skip=1"]
      else
        [before_commit.split("..").first]
      end

      Utils.popen_read(git, "-C", repo, "log", "--format=%h", "--abbrev=7", "--max-count=1", *args, "--", file).chomp
    end

    sig {
      params(
        repo:          T.any(Pathname, String),
        files:         T::Array[T.any(Pathname, String)],
        before_commit: T.nilable(String),
      ).returns([T.nilable(String), T::Array[String]])
    }
    def self.last_revision_commit_of_files(repo, files, before_commit: nil)
      args = if before_commit.nil?
        ["--skip=1"]
      else
        [before_commit.split("..").first]
      end

      # git log output format:
      #   <commit_hash>
      #   <file_path1>
      #   <file_path2>
      #   ...
      # return [<commit_hash>, [file_path1, file_path2, ...]]
      rev, *paths = Utils.popen_read(
        git, "-C", repo, "log",
        "--pretty=format:%h", "--abbrev=7", "--max-count=1",
        "--diff-filter=d", "--name-only", args: [*args, "--", *files]
      ).lines.map(&:chomp).reject(&:empty?)
      [rev, paths]
    end

    sig {
      params(repo: T.any(Pathname, String), file: T.any(Pathname, String), before_commit: T.nilable(String))
        .returns(String)
    }
    def self.last_revision_of_file(repo, file, before_commit: nil)
      relative_file = Pathname(file).relative_path_from(repo)
      commit_hash = last_revision_commit_of_file(repo, relative_file, before_commit:)
      file_at_commit(repo, file, commit_hash)
    end

    sig { params(repo: T.any(Pathname, String), file: T.any(Pathname, String), commit: String).returns(String) }
    def self.file_at_commit(repo, file, commit)
      relative_file = Pathname(file)
      relative_file = relative_file.relative_path_from(repo) if relative_file.absolute?
      Utils.popen_read(git, "-C", repo, "show", "#{commit}:#{relative_file}")
    end

    # The paths (relative to `repository`'s root) changed in its working tree
    # since it diverged from the upstream default branch. The base is the
    # `origin/HEAD` merge-base rather than the local default branch ref, which
    # is often stale (e.g. in worktrees and freshly-cloned taps); it falls back
    # to `main` when `origin/HEAD` is unavailable.
    sig { params(repository: T.any(Pathname, String)).returns(T::Array[String]) }
    def self.changed_files(repository)
      base_ref = Utils.popen_read(git, "-C", repository, "merge-base", "origin/HEAD", "HEAD").chomp.presence
      base_ref ||= "main"
      Utils.popen_read(git, "-C", repository, "diff", "--name-only", "--no-relative", base_ref).split("\n")
    end

    # Extract commit ID using `git get-tar-commit-id`.
    #
    # The file can be an uncompressed .tar or gzip-compressed .tar.gz.
    sig { params(file: T.any(Pathname, String)).returns(T.nilable(String)) }
    def self.get_tar_commit_id(file)
      file = Pathname(file)
      return unless file.file?
      return unless file.readable?

      # `git get-tar-commit-id` is documented to only read the first 1024 bytes.
      # See https://git-scm.com/docs/git-get-tar-commit-id
      headersize = 1024
      filename = file.basename.to_s
      header = if filename.end_with?(".tar.gz", ".tgz")
        Utils.popen_read("gunzip", "-c", "-q", "--", file) { |io| io.read(headersize) }
      elsif filename.end_with?(".tar")
        file.binread(headersize)
      end
      return if header.nil? || header.size < headersize

      commit = Utils.popen_write(git, "get-tar-commit-id") { |io| io.write(header) }
      return unless $CHILD_STATUS.success?

      commit.chomp.presence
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

    sig { params(author: T::Boolean, committer: T::Boolean).void }
    def self.set_name_email!(author: true, committer: true)
      if Homebrew::EnvConfig.git_name
        ENV["GIT_AUTHOR_NAME"] = Homebrew::EnvConfig.git_name if author
        ENV["GIT_COMMITTER_NAME"] = Homebrew::EnvConfig.git_name if committer
      end

      if Homebrew::EnvConfig.git_committer_name && committer
        ENV["GIT_COMMITTER_NAME"] = Homebrew::EnvConfig.git_committer_name
      end

      if Homebrew::EnvConfig.git_email
        ENV["GIT_AUTHOR_EMAIL"] = Homebrew::EnvConfig.git_email if author
        ENV["GIT_COMMITTER_EMAIL"] = Homebrew::EnvConfig.git_email if committer
      end

      return unless committer
      return unless Homebrew::EnvConfig.git_committer_email

      ENV["GIT_COMMITTER_EMAIL"] = Homebrew::EnvConfig.git_committer_email
    end

    sig { void }
    def self.setup_gpg!
      gnupg_bin = Utils::Path.formula_opt_bin("gnupg")
      return unless gnupg_bin.directory?

      ENV["PATH"] = PATH.new(ENV.fetch("PATH")).prepend(gnupg_bin).to_s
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
