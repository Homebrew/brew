# typed: strict
# frozen_string_literal: true

require "utils/timer"

# Strategy for downloading a CVS repository.
#
# @api public
class CVSDownloadStrategy < VCSDownloadStrategy
  sig {
    params(
      url:       String,
      name:      String,
      version:   T.nilable(T.any(String, Version)),
      tag:       T.nilable(String),
      branch:    T.nilable(String),
      revisions: T.nilable(T::Hash[T.any(Symbol, String), String]),
      revision:  T.nilable(String),
      # `module` is a reserved word, so it is read from `meta`, and `T.let` below rejects `T.anything`.
      meta:      T.untyped, # rubocop:disable Homebrew/NoUntypedKeywordRest
    ).void
  }
  def initialize(url, name, version, tag: nil, branch: nil, revisions: nil, revision: nil, **meta)
    super
    @url = T.let(@url.sub(%r{^cvs://}, ""), String)

    resolved_module = if meta.key?(:module)
      meta.fetch(:module)
    elsif !@url.match?(%r{:[^/]+$})
      name
    else
      parts = @url.split(":")
      mod = parts.pop
      raise ArgumentError, "CVS URL #{@url.inspect} does not end with a module name" if mod.nil?

      @url = T.let(parts.join(":"), String)
      mod
    end
    @module = T.let(resolved_module, String)
  end

  # Returns the most recent modified time for all files in the current working directory after stage.
  #
  # @api public
  sig { override.returns(Time) }
  def source_modified_time
    # Filter CVS's files because the timestamp for each of them is the moment
    # of clone.
    max_mtime = Time.at(0)
    cached_location.find do |f|
      Find.prune if f.directory? && f.basename.to_s == "CVS"
      next unless f.file?

      mtime = f.mtime
      max_mtime = mtime if mtime > max_mtime
    end
    max_mtime
  end

  private

  sig { override.params(sandbox: Sandbox).void }
  def allow_fetch_credentials(sandbox)
    # Only pserver uses `cvs login`, which writes the password cache read by checkout/update.
    return if @url.exclude?("pserver")

    sandbox.allow_read(path: password_file)
    sandbox.allow_write(path: password_file)
  end

  # Keep using the user's password cache when the sandbox replaces HOME.
  sig { returns(Pathname) }
  def password_file
    Pathname(ENV.fetch("CVS_PASSFILE") { "#{Dir.home}/.cvspass" }).expand_path
  end

  sig { override.returns(T::Hash[String, String]) }
  def env
    { "PATH"         => PATH.new("/usr/bin", Utils::Path.formula_opt_bin_path("cvs")).to_s,
      "CVS_PASSFILE" => password_file.to_s }
  end

  sig { override.returns(String) }
  def cache_tag
    "cvs"
  end

  sig { override.returns(T::Boolean) }
  def repo_valid?
    (cached_location/"CVS").directory?
  end

  sig { returns(T.nilable(String)) }
  def quiet_flag
    "-Q" unless verbose?
  end

  sig { override.params(timeout: T.nilable(Time)).void }
  def clone_repo(timeout: nil)
    # Login is only needed (and allowed) with pserver; skip for anoncvs.
    if @url.include? "pserver"
      command! "cvs", args:    [*quiet_flag, "-d", @url, "login"],
                      timeout: Utils::Timer.remaining(timeout)
    end

    command! "cvs",
             args:    [*quiet_flag, "-d", @url, "checkout", "-d", basename.to_s, @module],
             chdir:   cached_location.dirname,
             timeout: Utils::Timer.remaining(timeout)
  end

  sig { override.params(timeout: T.nilable(Time)).void }
  def update(timeout: nil)
    command! "cvs",
             args:    [*quiet_flag, "update"],
             chdir:   cached_location,
             timeout: Utils::Timer.remaining(timeout)
  end
end
