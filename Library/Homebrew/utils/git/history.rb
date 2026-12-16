# typed: strict
# frozen_string_literal: true

module Utils
  module Git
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
  end
end
