# typed: strict
# frozen_string_literal: true

require "utils/interrupts"

require "utils/text"

require "api"
require "commands"
require "settings"
require "utils/output"
require "utils/path"

# A {Tap} is used to encapsulate Homebrew formulae, casks and custom commands.
# Usually, it's synced with a remote Git repository. And it's likely
# a GitHub repository with the name of `user/homebrew-repository`. In such
# cases, `user/repository` will be used as the {#name} of this {Tap}, where
# {#user} represents the GitHub username and {#repository} represents the
# repository name without the leading `homebrew-`.
# Repository operations share cached tap metadata and its invalidation lifecycle.
class Tap # rubocop:disable Metrics/ClassLength
  extend T::Generic
  extend Cacheable
  extend Utils::Output::Mixin
  include Utils::Output::Mixin
  include Utils::Path

  Cache = type_template { { fixed: T::Hash[Symbol, T.untyped] } }

  HOMEBREW_TAP_CASK_RENAMES_FILE = "cask_renames.json"
  private_constant :HOMEBREW_TAP_CASK_RENAMES_FILE
  HOMEBREW_TAP_FORMULA_RENAMES_FILE = "formula_renames.json"
  private_constant :HOMEBREW_TAP_FORMULA_RENAMES_FILE
  HOMEBREW_TAP_MIGRATIONS_FILE = "tap_migrations.json"
  private_constant :HOMEBREW_TAP_MIGRATIONS_FILE
  # Holds `{ "required": true }` in a tap that publishes an attestation with every bottle.
  HOMEBREW_TAP_ATTESTATIONS_FILE = "attestations.json"
  HOMEBREW_TAP_AUTOBUMP_FILE = ".github/autobump.txt"
  private_constant :HOMEBREW_TAP_AUTOBUMP_FILE
  HOMEBREW_TAP_SYNCED_VERSIONS_FORMULAE_FILE = "synced_versions_formulae.json"
  private_constant :HOMEBREW_TAP_SYNCED_VERSIONS_FORMULAE_FILE
  HOMEBREW_TAP_DISABLED_NEW_USR_LOCAL_RELOCATION_FORMULAE_FILE = "disabled_new_usr_local_relocation_formulae.json"
  private_constant :HOMEBREW_TAP_DISABLED_NEW_USR_LOCAL_RELOCATION_FORMULAE_FILE
  HOMEBREW_TAP_AUDIT_EXCEPTIONS_DIR = "audit_exceptions"
  private_constant :HOMEBREW_TAP_AUDIT_EXCEPTIONS_DIR
  HOMEBREW_TAP_STYLE_EXCEPTIONS_DIR = "style_exceptions"
  private_constant :HOMEBREW_TAP_STYLE_EXCEPTIONS_DIR

  HOMEBREW_TAP_JSON_FILES = %W[
    #{HOMEBREW_TAP_FORMULA_RENAMES_FILE}
    #{HOMEBREW_TAP_CASK_RENAMES_FILE}
    #{HOMEBREW_TAP_MIGRATIONS_FILE}
    #{HOMEBREW_TAP_SYNCED_VERSIONS_FORMULAE_FILE}
    #{HOMEBREW_TAP_DISABLED_NEW_USR_LOCAL_RELOCATION_FORMULAE_FILE}
    #{HOMEBREW_TAP_AUDIT_EXCEPTIONS_DIR}/*.json
    #{HOMEBREW_TAP_STYLE_EXCEPTIONS_DIR}/*.json
  ].freeze

  # `RuntimeError` so `brew.rb` reports it as a user error rather than a bug.
  class InvalidNameError < RuntimeError; end

  # Fetch a {Tap} by name.
  #
  # @api public
  sig { params(user: String, repository: T.nilable(String)).returns(Tap) }
  def self.fetch(user, repository = nil)
    user, repository = user.split("/", 2) if repository.nil?

    if user.nil? || repository.nil? ||
       [user, repository].any? { |part| part.include?("/") || Utils::INVALID_PATH_COMPONENTS.include?(part) }
      raise InvalidNameError, "Invalid tap name: '#{[*user, *repository].join("/")}'"
    end

    # We special case homebrew and linuxbrew so that users don't have to shift in a terminal.
    user = user.capitalize if ["homebrew", "linuxbrew"].include?(user)
    repository = repository.sub(HOMEBREW_OFFICIAL_REPO_PREFIXES_REGEX, "")

    return CoreTap.instance if ["Homebrew", "Linuxbrew"].include?(user) && ["core", "homebrew"].include?(repository)
    return CoreCaskTap.instance if user == "Homebrew" && repository == "cask"

    taps = cache[:taps] ||= T.let({}, T::Hash[String, Tap])
    taps["#{user}/#{repository}".downcase] ||= new(user, repository)
  end

  # Get a {Tap} from its path or a path inside of it.
  #
  # @api public
  sig { params(path: T.any(Pathname, String)).returns(T.nilable(Tap)) }
  def self.from_path(path)
    match = File.expand_path(path).match(HOMEBREW_TAP_PATH_REGEX)

    return unless match
    return unless (user = match[:user])
    return unless (repository = match[:repository])

    fetch(user, repository)
  end

  sig { params(name: String).returns(T.nilable([Tap, String])) }
  def self.with_formula_name(name)
    return unless (match = name.match(HOMEBREW_TAP_FORMULA_REGEX))

    user, repository, name = match.values_at(:user, :repository, :name)
    return if !user || !repository || !name

    # Relative paths are not taps.
    return if [user, repository].intersect?([".", ".."])

    tap = fetch(user, repository)
    [tap, name.downcase]
  end

  sig { params(token: String).returns(T.nilable([Tap, String])) }
  def self.with_cask_token(token)
    return unless (match = token.match(HOMEBREW_TAP_CASK_REGEX))

    user, repository, token = match.values_at(:user, :repository, :token)
    return if !user || !repository || !token

    # Relative paths are not taps.
    return if [user, repository].intersect?([".", ".."])

    tap = fetch(user, repository)
    [tap, token.downcase]
  end

  sig { returns(T::Array[String]) }
  def self.allowed_taps
    allowed_taps = Homebrew::EnvConfig.allowed_taps.to_s
    cache[:"allowed_taps_#{allowed_taps}"] ||= tap_list_references(allowed_taps, "HOMEBREW_ALLOWED_TAPS")
  end

  sig { returns(T::Array[String]) }
  def self.forbidden_taps
    forbidden_taps = Homebrew::EnvConfig.forbidden_taps.to_s.tr(" ", "_")
    cache_key = :"forbidden_taps_#{forbidden_taps}"
    cache[cache_key] ||= tap_list_references(Homebrew::EnvConfig.forbidden_taps.to_s, "HOMEBREW_FORBIDDEN_TAPS")
  end

  # Whether an allow/forbid/trust list reference is a remote URL or local path rather than a
  # `user/repository` tap name (which can only match a tap on its default GitHub remote).
  # A genuine remote reference is a URL (contains `://`), scp-like syntax (`[user@]host:path`,
  # i.e. a non-empty path after a `:` before any `/`, the same way Git itself detects scp syntax)
  # or a local path (starts with `/`, `.` or `~`). A bare `foo@bar` or `host:` is not one.
  sig { params(reference: String).returns(T::Boolean) }
  def self.remote_reference?(reference)
    reference.match?(%r{\A[^/]+:.}) || reference.start_with?("/", ".", "~")
  end

  # Hosts where a `.git` suffix and trailing slashes are known not to change which repository a
  # remote identifies, so we can safely strip them. We don't assume this for arbitrary hosts
  # (including self-hosted GitLab, Forgejo, and GitHub Enterprise) where `repo.git` and `repo`
  # may differ.
  NORMALIZE_REMOTE_HOSTS = %w[codeberg.org github.com gitlab.com].freeze

  # An optional RFC 3986-ish `scheme://` (e.g. `https://`, `ssh://` or `git+https://`) followed by
  # optional `user@` userinfo: the part of a remote URL that can precede the host.
  REMOTE_SCHEME_USERINFO_REGEX = %r{(?:[a-z][a-z0-9+.-]*://)?(?:[^@/]+@)?}
  # The leading `<scheme>://<user>@github.com/` of a GitHub URL or the SCP-style `<user>@github.com:`
  # shorthand. The `:` form is only SCP syntax when there is no scheme; with a scheme a `:` starts a
  # port rather than the path, so it must not be rewritten.
  GITHUB_REMOTE_PREFIX_REGEX =
    %r{\A(?:[a-z][a-z0-9+.-]*://(?:[^@/]+@)?github\.com/|(?:[^@/]+@)?github\.com:)}
  # The host of a remote: the first `/`- or `:`-delimited segment after any scheme and userinfo.
  REMOTE_HOST_REGEX = %r{\A#{REMOTE_SCHEME_USERINFO_REGEX.source}([^/:]+)}
  GIT_REDIRECT_REMOTE_REGEX = /redirecting to (?<remote>\S+)/i
  private_constant :GIT_REDIRECT_REMOTE_REGEX

  # On GitHub the scheme and userinfo are insignificant (any of HTTPS, SSH SCP syntax, `ssh://` or
  # `git://` identify the same repository), so those forms are canonicalised to HTTPS. For hosts in
  # {NORMALIZE_REMOTE_HOSTS} a `.git` suffix and trailing slashes are also insignificant, so we
  # strip them; we don't assume that for other hosts.
  sig { params(remote: T.nilable(String)).returns(T.nilable(String)) }
  def self.normalize_remote(remote)
    return if remote.blank?

    remote = remote.strip.downcase

    # Canonicalise every GitHub remote form to `https://github.com/<owner>/<repo>` so SSH and
    # HTTPS remotes for the same repository compare equal.
    remote = remote.sub(GITHUB_REMOTE_PREFIX_REGEX, "https://github.com/")

    # Only strip `.git`/trailing slashes for hosts where this is known to be safe.
    host = remote[REMOTE_HOST_REGEX, 1]
    return remote unless NORMALIZE_REMOTE_HOSTS.include?(host)

    remote.sub(%r{/+\z}, "").delete_suffix(".git")
  end

  # Converts a remote URL to the canonical trust-list reference for the tap it identifies.
  # A default-style GitHub remote canonicalises to the `owner/repo` name form (matching how
  # {#reference} works for an installed tap); any other remote is stored as the normalised URL.
  # Returns `nil` if the URL is blank or otherwise invalid.
  sig { params(url: String).returns(T.nilable(String)) }
  def self.remote_to_reference(url)
    normalised = normalize_remote(url)
    return if normalised.blank?

    remote_repository = normalised[HOMEBREW_TAP_REPOSITORY_REGEX, :remote_repository]
    return normalised unless remote_repository

    tap = fetch(remote_repository)
    if same_remote?(normalised, tap.default_remote)
      tap.name
    else
      normalised
    end
  rescue InvalidNameError
    normalised
  end

  sig { params(first: T.nilable(String), second: T.nilable(String)).returns(T::Boolean) }
  def self.same_remote?(first, second)
    first = normalize_remote(first)
    first.present? && first == normalize_remote(second)
  end

  # Normalise `user/repository` entries in a tap allow/forbid list to canonical tap names,
  # warning about invalid ones, while preserving remote URL or path entries verbatim.
  sig { params(env_taps: String, env_var: String).returns(T::Array[String]) }
  def self.tap_list_references(env_taps, env_var)
    env_taps.split.filter_map do |reference|
      next reference if remote_reference?(reference)

      Tap.fetch(reference).name
    rescue Tap::InvalidNameError
      opoo "Invalid tap name in `$#{env_var}`: #{reference}"
      nil
    end.freeze
  end

  class << self
    extend T::Generic

    Elem = type_member(:out) { { fixed: Tap } }

    # Provides enumeration over all installed {Tap}s.
    #
    # @api public
    include Enumerable
  end

  # The user name of this {Tap}. Usually, it's the GitHub username of
  # this {Tap}'s remote repository.
  #
  # @api public
  sig { returns(String) }
  attr_reader :user

  # The repository name of this {Tap} without the leading `homebrew-`.
  #
  # @api public
  sig { returns(String) }
  attr_reader :repository

  # The repository name of this {Tap} including the leading `homebrew-`.
  #
  # @api public
  sig { returns(String) }
  attr_reader :full_repository

  # The name of this {Tap}. It combines {#user} and {#repository} with a slash.
  # {#name} is always in lowercase.
  # e.g. `user/repository`
  #
  # @api public
  sig { returns(String) }
  attr_reader :name

  # The string representation of this {Tap}, returning its {#name}.
  #
  # @api public
  sig { returns(String) }
  def to_s = name

  # The full name of this {Tap}, including the `homebrew-` prefix.
  # It combines {#user} and 'homebrew-'-prefixed {#repository} with a slash.
  # e.g. `user/homebrew-repository`
  #
  # @api public
  sig { returns(String) }
  attr_reader :full_name

  # The local path to this {Tap}.
  # e.g. `/usr/local/Library/Taps/user/homebrew-repository`
  #
  # @api public
  sig { returns(Pathname) }
  attr_reader :path

  # The git repository of this {Tap}.
  sig { returns(GitRepository) }
  attr_reader :git_repository

  # Always use `Tap.fetch` instead of `Tap.new`.
  private_class_method :new

  sig { params(user: String, repository: String).void }
  def initialize(user, repository)
    @potential_formula_dirs = T.let(nil, T.nilable(T::Array[Pathname]))
    @formula_file_regex = T.let(nil, T.nilable(Regexp))
    @disabled_new_usr_local_relocation_formulae = T.let(nil, T.nilable(T::Array[String]))

    require "git_repository"

    @user = user
    @repository = repository
    @name = T.let("#{@user}/#{@repository}".downcase, String)
    @full_repository = T.let("homebrew-#{@repository}", String)
    @full_name = T.let("#{@user}/#{@full_repository}", String)
    path = HOMEBREW_TAP_DIRECTORY/@full_name.downcase
    @path = T.let(path, Pathname)
    @git_repository = T.let(GitRepository.new(@path), GitRepository)
  end

  # Clear internal cache.
  sig { void }
  def clear_cache
    @remote = nil
    @git_head = nil
    @repository_var_suffix = T.let(nil, T.nilable(String))
    remove_instance_variable(:@private) if instance_variable_defined?(:@private)

    @formula_dir = T.let(nil, T.nilable(Pathname))
    @formula_files = T.let(nil, T.nilable(T::Array[Pathname]))
    @formula_files_by_name = T.let(nil, T.nilable(T::Hash[String, Pathname]))
    @formula_names = T.let(nil, T.nilable(T::Array[String]))
    @prefix_to_versioned_formulae_names = T.let(nil, T.nilable(T::Hash[String, T::Array[String]]))
    @formula_renames = T.let(nil, T.nilable(T::Hash[String, String]))
    @formula_reverse_renames = T.let(nil, T.nilable(T::Hash[String, T::Array[String]]))

    @cask_dir = T.let(nil, T.nilable(Pathname))
    @cask_files = T.let(nil, T.nilable(T::Array[Pathname]))
    @cask_files_by_name = T.let(nil, T.nilable(T::Hash[String, Pathname]))
    @cask_tokens = T.let(nil, T.nilable(T::Array[String]))
    @cask_renames = T.let(nil, T.nilable(T::Hash[String, String]))
    @cask_reverse_renames = T.let(nil, T.nilable(T::Hash[String, T::Array[String]]))

    @alias_dir = T.let(nil, T.nilable(Pathname))
    @alias_files = T.let(nil, T.nilable(T::Array[Pathname]))
    @aliases = nil
    @alias_table = T.let(nil, T.nilable(T::Hash[String, String]))
    @alias_reverse_table = T.let(nil, T.nilable(T::Hash[String, T::Array[String]]))

    @command_dir = T.let(nil, T.nilable(Pathname))
    @command_files = T.let(nil, T.nilable(T::Array[Pathname]))

    @tap_migrations = T.let(nil, T.nilable(T::Hash[String, String]))
    @reverse_tap_migrations_renames = T.let(nil, T.nilable(T::Hash[String, T::Array[String]]))

    @audit_exceptions = nil
    @style_exceptions = nil
    @synced_versions_formulae = T.let(nil, T.nilable(T::Array[T::Array[String]]))

    @config = nil
  end

  sig { params(path: Pathname).returns(T.nilable(Pathname)) }
  def worktree_source_tap_path_for(path:)
    return unless (git_file = path/".git").file?
    return unless (git_dir = git_file.read[/\Agitdir: (.+)\n?\z/, 1])

    worktrees = (path/git_dir).dirname

    # A linked worktree points at `<source>/.git/worktrees/<name>`, so use
    # the matching source tap when it is already checked out there.
    if worktrees.basename.to_s == "worktrees" && worktrees.dirname.basename.to_s == ".git"
      source_path = worktrees.dirname.dirname
      return source_path if path != HOMEBREW_REPOSITORY

      main_tap = source_tap_path(source_path)
      return main_tap if main_tap
    end

    Utils.popen_read("git", "-C", path, "worktree", "list", "--porcelain")
         .each_line do |line|
      next unless line.start_with?("worktree ")

      candidate = source_tap_path(Pathname(line.delete_prefix("worktree ").chomp))
      return candidate if candidate
    end

    nil
  end

  sig { overridable.void }
  def ensure_installed!
    return if installed?

    install
  end

  # The remote path to this {Tap}.
  # e.g. `https://github.com/user/homebrew-repository`
  #
  # @api public
  sig { overridable.returns(T.nilable(String)) }
  def remote
    return default_remote unless installed?

    @remote ||= T.let(git_repository.origin_url, T.nilable(String))
  end

  # The remote repository name of this {Tap}.
  # e.g. `user/homebrew-repository`
  #
  # @api public
  sig { returns(T.nilable(String)) }
  def remote_repository
    return unless (remote = self.remote)
    return unless (match = remote.match(HOMEBREW_TAP_REPOSITORY_REGEX))

    @remote_repository ||= T.let(match[:remote_repository], T.nilable(String))
  end

  # The default remote path to this {Tap}.
  sig { returns(String) }
  def default_remote
    "https://github.com/#{full_name}"
  end

  sig { returns(String) }
  def repository_var_suffix
    @repository_var_suffix ||= path.to_s
                                   .delete_prefix(HOMEBREW_TAP_DIRECTORY.to_s)
                                   .tr("^A-Za-z0-9", "_")
                                   .upcase
  end

  # Check whether this {Tap} is a Git repository.
  #
  # @api public
  sig { returns(T::Boolean) }
  def git?
    git_repository.git_repository?
  end

  # Git branch for this {Tap}.
  #
  # @api public
  sig { returns(T.nilable(String)) }
  def git_branch
    raise TapUnavailableError, name unless installed?

    git_repository.branch_name
  end

  # Git HEAD for this {Tap}.
  #
  # @api public
  sig { returns(T.nilable(String)) }
  def git_head
    raise TapUnavailableError, name unless installed?

    @git_head ||= T.let(git_repository.head_ref, T.nilable(String))
  end

  # Time since last git commit for this {Tap}.
  #
  # @api public
  sig { returns(T.nilable(String)) }
  def git_last_commit
    raise TapUnavailableError, name unless installed?

    git_repository.last_committed
  end

  # The issues URL of this {Tap}.
  # e.g. `https://github.com/user/homebrew-repository/issues`
  #
  # @api public
  sig { returns(T.nilable(String)) }
  def issues_url
    return if !official? && custom_remote?

    "#{default_remote}/issues"
  end

  # Check whether this {Tap} is an official Homebrew tap.
  #
  # @api public
  sig { returns(T::Boolean) }
  def official?
    user == "Homebrew"
  end

  # Check whether the remote of this {Tap} is a private repository.
  #
  # @api public
  sig { returns(T::Boolean) }
  def private?
    return @private unless @private.nil?

    require "utils/github"

    private_repo = begin
      if core_tap? || core_cask_tap?
        false
      elsif custom_remote? || (value = GitHub.private_repo?(full_name)).nil?
        true
      else
        value
      end
    rescue GitHub::API::Error
      true
    end
    @private = T.let(private_repo, T.nilable(T::Boolean))
    private_repo
  end

  # {TapConfig} of this {Tap}.
  sig { returns(TapConfig) }
  def config
    return @config if @config

    raise TapUnavailableError, name unless installed?

    config = TapConfig.new(self)
    @config = T.let(config, T.nilable(TapConfig))
    config
  end

  # Check whether this {Tap} is installed.
  #
  # @api public
  sig { returns(T::Boolean) }
  def installed?
    path.directory?
  end

  # Check whether this {Tap} is a shallow clone.
  sig { returns(T::Boolean) }
  def shallow?
    git_repository.shallow?
  end

  sig { overridable.returns(T::Boolean) }
  def core_tap?
    false
  end

  sig { returns(T::Boolean) }
  def core_cask_tap?
    false
  end

  sig { params(output: String, quiet: T::Boolean, update_receipts: T::Boolean).void }
  def update_remote_from_git_redirect!(output, quiet: false, update_receipts: true)
    output.each_line do |line|
      next unless (match = line.match(GIT_REDIRECT_REMOTE_REGEX))
      next unless (redirected_remote = match[:remote])

      apply_redirected_remote!(redirected_remote, quiet:, update_receipts:)
      break
    end
  end

  sig { params(redirected_remote: String, quiet: T::Boolean, update_receipts: T::Boolean).void }
  def apply_redirected_remote!(redirected_remote, quiet: false, update_receipts: true)
    old_name = name
    old_remote = remote
    old_path = path
    return if old_remote.present? && self.class.same_remote?(old_remote, redirected_remote)

    redirected_reference = Tap.remote_to_reference(redirected_remote)
    redirect_target = self
    if redirected_reference.present? && !Tap.remote_reference?(redirected_reference)
      redirect_target = Tap.fetch(redirected_reference)
    end

    # Redirect targets must pass the same allow/forbid checks as requested remotes.
    if (reason = redirect_target.installation_restriction(remote: redirected_remote))
      raise TapRedirectNotAllowedError, "#{old_name} was redirected to #{redirected_remote} but this tap\n#{reason}"
    end

    require "trust"
    renamed = old_name != redirect_target.name
    unsafe_redirect = redirect_requires_trust?(redirected_remote, redirect_target, renamed:)
    move_tap = renamed && !redirect_target.installed?
    destination_tap = move_tap ? redirect_target : self
    unsafe_redirect ||= redirect_inherits_trust?(destination_tap, redirected_remote)
    if unsafe_redirect
      raise TapRedirectNotAllowedError,
            "Refusing automatic redirect from #{old_name} to #{redirected_remote}.\n" \
            "Untap #{old_name}, then tap the new location directly to review its source and trust."
    end

    if move_tap
      redirect_target.path.dirname.mkpath
      FileUtils.mv(old_path, redirect_target.path)
      rmdir_if_possible(old_path.parent)

      @user = redirect_target.user
      @repository = redirect_target.repository
      @name = redirect_target.name
      @full_repository = redirect_target.full_repository
      @full_name = redirect_target.full_name
      @path = redirect_target.path
      @git_repository = GitRepository.new(@path)
      clear_cache
    end

    SystemCommand.safe_system "git", "-C", path, "remote", "set-url", "origin", "--end-of-options", redirected_remote
    clear_cache
    Tap.clear_cache

    trust_invalidated = Homebrew::Trust.invalidate_tap_references!(old_name, remote: old_remote)

    update_redirected_receipts(old_name, old_path) if update_receipts

    return if quiet

    message = "Redirected tap #{old_name} to tap #{name}"
    message = "Redirected tap #{name} remote to #{redirected_remote}" if old_name == name
    $stderr.ohai(message)
    trust_status = trust_invalidated ? "Untrusted" : "Not trusted"
    $stderr.puts "#{trust_status} tap: #{old_name}"
  end

  sig { params(args: T::Array[T.any(String, Pathname)], chdir: T.nilable(Pathname)).returns(T.untyped) }
  def git_command!(args, chdir: nil)
    require "system_command"

    # Disable Git hooks (e.g. a `core.hooksPath` set by `git lfs install`),
    # which can break tap Git operations.
    # Keep in sync with the `git` wrappers in cmd/update.sh and cmd/update-reset.sh.
    args = ["-c", "core.hooksPath=#{File::NULL}", *args]
    SystemCommand.run!("git", args:, chdir:, env: { "GIT_TERMINAL_PROMPT" => "0" }, print_stderr: true)
  end

  # Install this {Tap}.
  #
  # @param clone_target If passed, it will be used as the clone remote.
  # @param quiet If set, suppress all output.
  # @param custom_remote If set, change the tap's remote if already installed.
  # @param verify If set, verify trusted formulae and casks and all aliases in the tap are valid.
  # @param force If set, force core and cask taps to install even under API mode.
  #
  # @api public
  sig {
    overridable.params(
      quiet:         T::Boolean,
      clone_target:  T.nilable(T.any(Pathname, String)),
      custom_remote: T::Boolean,
      verify:        T::Boolean,
      force:         T::Boolean,
    ).void
  }
  def install(quiet: false, clone_target: nil,
              custom_remote: false, verify: false, force: false)
    require "descriptions"
    require "readall"
    require "trust"

    check_tap_installation!(custom_remote:, clone_target:)

    requested_remote = (clone_target || default_remote).to_s

    check_existing_remote(clone_target, requested_remote, custom_remote:)

    if (reason = installation_restriction(remote: requested_remote))
      odie "The installation of the #{full_name} was requested but this tap\n#{reason}"
    end

    # ensure git is installed
    Utils::Git.ensure_installed!

    if installed?
      fetch_existing_tap(requested_remote, quiet:)
      return
    end

    worktree_source_tap_path = worktree_source_for_install(clone_target, force:)

    clear_cache
    Tap.clear_cache

    $stderr.ohai "Tapping #{name}" unless quiet

    quiet_args = quiet ? ["--quiet"] : []
    begin
      if worktree_source_tap_path
        add_tap_worktree(worktree_source_tap_path, quiet_args)
      else
        # Override the user's default remote name and template and prevent
        # `fsmonitor` from watching this repository.
        result = git_command!([
          "clone", "--origin=origin", *quiet_args, "--template=", "--config", "core.fsmonitor=false",
          "--end-of-options", requested_remote, path.to_s
        ])
        # This tap is removed again if it fails verification below.
        update_remote_from_git_redirect!(result.stderr, quiet:, update_receipts: false)
      end

      verify_tap! if verify
    rescue Interrupt, RuntimeError
      Utils::Interrupts.ignore do
        # wait for git to possibly cleanup the top directory when interrupt happens.
        sleep 0.1
        FileUtils.rm_rf path
        rmdir_if_possible(path.parent)
      end
      raise
    end

    Commands.rebuild_commands_completion_list
    link_completions_and_manpages

    formatted_contents = Utils::Text.to_sentence(contents).presence&.prepend(" ")
    $stderr.puts "Tapped#{formatted_contents} (#{path.abv})." unless quiet

    update_description_cache(install: true)
    update_untapped_official_taps(install: true)

    return if clone_target || quiet

    print_private_tap_advice
  end

  sig { void }
  def link_completions_and_manpages
    require "utils/link"

    command = "brew tap --repair"
    Utils::Link.link_manpages(path, command)

    require "completions"
    Homebrew::Completions.show_completions_message_if_needed
    if official_git_checkout? || Homebrew::Completions.link_completions?
      Utils::Link.link_completions(path, command)
    else
      Utils::Link.unlink_completions(path)
    end
  end

  sig { params(requested_remote: T.nilable(T.any(Pathname, String)), quiet: T::Boolean).void }
  def fix_remote_configuration(requested_remote: nil, quiet: false)
    if requested_remote.present?
      previous_remote = remote
      path.cd do
        SystemCommand.safe_system "git", "remote", "set-url", "origin", "--end-of-options", requested_remote
        SystemCommand.safe_system "git", "config", "remote.origin.fetch", "+refs/heads/*:refs/remotes/origin/*"
      end
      $stderr.ohai "#{name}: changed remote from #{previous_remote} to #{requested_remote}" unless quiet
      clear_cache
    end
    return unless remote

    current_upstream_head = git_repository.origin_branch_name
    return if current_upstream_head.present? && requested_remote.blank? &&
              git_repository.origin_has_branch?(current_upstream_head)

    args = %w[fetch]
    args << "--quiet" if quiet
    args << "origin"
    args << "+refs/heads/*:refs/remotes/origin/*"
    result = git_command!(args, chdir: path)
    update_remote_from_git_redirect!(result.stderr, quiet:)
    git_repository.set_head_origin_auto

    new_upstream_head = git_repository.origin_branch_name
    raise "Could not determine the default branch of #{name}" if new_upstream_head.nil?

    current_upstream_head ||= new_upstream_head
    return if new_upstream_head == current_upstream_head

    SystemCommand.safe_system "git", "-C", path, "config", "remote.origin.fetch",
                              "+refs/heads/*:refs/remotes/origin/*"
    git_repository.rename_branch old: current_upstream_head, new: new_upstream_head
    git_repository.set_upstream_branch local: new_upstream_head, origin: new_upstream_head

    return if quiet

    $stderr.ohai "#{name}: changed default branch name from #{current_upstream_head} to #{new_upstream_head}"
  end

  # Uninstall this {Tap}.
  #
  # @api public
  sig { overridable.params(manual: T::Boolean).void }
  def uninstall(manual: false)
    require "descriptions"
    raise TapUnavailableError, name unless installed?

    $stderr.puts "Untapping #{name}..."

    abv = path.abv
    formatted_contents = Utils::Text.to_sentence(contents).presence&.prepend(" ")

    update_description_cache(install: false)

    require "utils/link"
    Utils::Link.unlink_manpages(path)
    Utils::Link.unlink_completions(path)
    if (worktree_source_tap_path = worktree_source_tap_path_for(path:))
      SystemCommand.safe_system "git", "-C", worktree_source_tap_path, "worktree", "remove", "--force", path
    end
    FileUtils.rm_r(path) if path.exist?
    rmdir_if_possible(path.parent)
    $stderr.puts "Untapped#{formatted_contents} (#{abv})."

    Commands.rebuild_commands_completion_list
    clear_cache
    Tap.clear_cache

    update_untapped_official_taps(install: false) if manual
  end

  # Check whether the {#remote} of {Tap} is customized.
  #
  # @api public
  sig { returns(T::Boolean) }
  def custom_remote?
    return true unless (remote = self.remote)

    !self.class.same_remote?(remote, default_remote)
  end

  # Unlike {#custom_remote?} this is false when no remote is set, so a remote-less
  # local tap is still matched by its {#name} rather than requiring a URL.
  sig { returns(T::Boolean) }
  def uses_custom_remote?
    remote.present? && custom_remote?
  end

  # The canonical allow/forbid/trust list reference for this {Tap}. Pass `remote` to resolve against
  # a not-yet-cloned remote (e.g. a Brewfile `clone_target`) instead of the installed one.
  sig { params(remote: T.nilable(String)).returns(String) }
  def reference(remote: nil)
    remote = remote.presence || self.remote
    return name if remote.nil? || self.class.same_remote?(remote, default_remote)

    remote
  end

  # A `user/repository` reference matches only a tap on its default GitHub remote; a tap with a
  # custom remote must be referenced by URL. The `remote` keyword matches a not-yet-installed remote.
  sig { params(reference: String, remote: T.nilable(String)).returns(T::Boolean) }
  def matches_reference?(reference, remote: self.remote)
    if self.class.remote_reference?(reference)
      self.class.same_remote?(reference, remote)
    else
      uses_custom_remote = remote.present? && !self.class.same_remote?(remote, default_remote)
      !uses_custom_remote && name == reference.downcase
    end
  end

  # Path to the directory of all {Formula} files for this {Tap}.
  #
  # @api public
  sig { overridable.returns(Pathname) }
  def formula_dir
    # Official formulae taps always use this directory, saves time to hardcode.
    @formula_dir ||= if official?
      path/"Formula"
    else
      potential_formula_dirs.find(&:directory?) || (path/"Formula")
    end
  end

  sig { returns(T::Array[Pathname]) }
  def potential_formula_dirs
    @potential_formula_dirs ||= [path/"Formula", path/"HomebrewFormula", path].freeze
  end

  sig { overridable.params(name: String).returns(Pathname) }
  def new_formula_path(name)
    formula_dir/"#{name.downcase}.rb"
  end

  # Path to the directory of all {Cask} files for this {Tap}.
  #
  # @api public
  sig { returns(Pathname) }
  def cask_dir
    @cask_dir ||= path/"Casks"
  end

  sig { params(token: String).returns(Pathname) }
  def new_cask_path(token)
    cask_dir/"#{token.downcase}.rb"
  end

  sig { params(token: String).returns(String) }
  def relative_cask_path(token)
    new_cask_path(token).to_s
                        .delete_prefix("#{path}/")
  end

  sig { returns(T::Array[String]) }
  def contents
    { "command" => command_files.count, "cask" => cask_files.count, "formula" => formula_files.count }
      .filter_map do |type, count|
        Utils.pluralize(type, count, include_count: true) if count.positive?
      end
  end

  # An array of all {Formula} files of this {Tap}.
  sig { overridable.returns(T::Array[Pathname]) }
  def formula_files
    @formula_files ||= if formula_dir.directory?
      if formula_dir == path
        # We only want the top level here so we don't treat commands & casks as formulae.
        # Sharding is only supported in Formula/ and HomebrewFormula/.
        Pathname.glob(formula_dir/"*.rb")
      else
        glob = core_tap? ? "**/*.{rb,jsonc}" : "**/*.rb"
        Pathname.glob(formula_dir/glob).sort_by(&:to_s)
      end
    else
      []
    end
  end

  # A mapping of {Formula} names to {Formula} file paths.
  sig { overridable.returns(T::Hash[String, Pathname]) }
  def formula_files_by_name
    @formula_files_by_name ||= package_files_by_name(formula_files)
  end

  # An array of all {Cask} files of this {Tap}.
  sig { returns(T::Array[Pathname]) }
  def cask_files
    @cask_files ||= if cask_dir.directory?
      glob = core_cask_tap? ? "**/*.{rb,jsonc}" : "**/*.rb"
      Pathname.glob(cask_dir/glob).sort_by(&:to_s)
    else
      []
    end
  end

  # A mapping of {Cask} tokens to {Cask} file paths.
  sig { returns(T::Hash[String, Pathname]) }
  def cask_files_by_name
    @cask_files_by_name ||= package_files_by_name(cask_files)
  end

  # accepts the relative path of a file from {Tap}'s path
  sig { params(file: String).returns(T::Boolean) }
  def formula_file?(file)
    (core_tap? || file.end_with?(".rb")) && file.match?(formula_file_regex)
  end

  # accepts the relative path of a file from {Tap}'s path
  sig { params(file: String).returns(T::Boolean) }
  def cask_file?(file)
    (core_cask_tap? || file.end_with?(".rb")) && file.match?(CASK_FILE_REGEX)
  end

  # An array of all {Formula} names of this {Tap}.
  sig { overridable.returns(T::Array[String]) }
  def formula_names
    @formula_names ||= formula_files.map { formula_file_to_name(it) }
  end

  # A hash of all {Formula} name prefixes to versioned {Formula} in this {Tap}.
  sig { returns(T::Hash[String, T::Array[String]]) }
  def prefix_to_versioned_formulae_names
    @prefix_to_versioned_formulae_names ||= formula_names
                                            .select { |name| name.include?("@") }
                                            .group_by { |name| name.sub(/@[\d.]+(?=-full$|$)/, "") }
                                            .transform_values(&:sort)
                                            .freeze
  end

  # An array of all {Cask} tokens of this {Tap}.
  sig { returns(T::Array[String]) }
  def cask_tokens
    @cask_tokens ||= cask_files.map { formula_file_to_name(it) }
  end

  # Path to the directory of all alias files for this {Tap}.
  sig { overridable.returns(Pathname) }
  def alias_dir
    @alias_dir ||= path/"Aliases"
  end

  # An array of all alias files of this {Tap}.
  sig { returns(T::Array[Pathname]) }
  def alias_files
    @alias_files ||= Pathname.glob("#{alias_dir}/*").select(&:file?)
  end

  # An array of all aliases of this {Tap}.
  sig { returns(T::Array[String]) }
  def aliases
    @aliases ||= T.let(alias_table.keys, T.nilable(T::Array[String]))
  end

  # Mapping from aliases to formula names.
  sig { overridable.returns(T::Hash[String, String]) }
  def alias_table
    @alias_table ||= alias_files.to_h do |alias_file|
      [alias_file_to_name(alias_file),
       formula_file_to_name(resolved_path(alias_file))]
    end
  end

  # Mapping from formula names to aliases.
  sig { returns(T::Hash[String, T::Array[String]]) }
  def alias_reverse_table
    @alias_reverse_table ||= alias_table.each_with_object({}) do |(alias_name, formula_name), alias_reverse_table|
      alias_reverse_table[formula_name] ||= []
      alias_reverse_table[formula_name] << alias_name
    end
  end

  sig { returns(Pathname) }
  def command_dir
    @command_dir ||= path/"cmd"
  end

  # An array of all commands files of this {Tap}.
  sig { returns(T::Array[Pathname]) }
  def command_files
    @command_files ||= if command_dir.directory?
      Commands.find_commands(command_dir)
    else
      []
    end
  end

  sig { returns(T::Hash[String, T.untyped]) }
  def to_hash
    require "trust"

    hash = {
      "name"          => name,
      "user"          => user,
      "repo"          => repository,
      "repository"    => repository,
      "path"          => path.to_s,
      "installed"     => installed?,
      "official"      => official?,
      "trusted"       => Homebrew::Trust.trusted_tap?(self),
      "formula_names" => formula_names,
      "cask_tokens"   => cask_tokens,
    }

    if installed?
      hash["formula_files"] = formula_files.map(&:to_s)
      hash["cask_files"] = cask_files.map(&:to_s)
      hash["command_files"] = command_files.map(&:to_s)
      hash["remote"] = remote
      hash["custom_remote"] = custom_remote?
      hash["private"] = private?
      hash["HEAD"] = git_head || "(none)"
      hash["last_commit"] = git_last_commit || "never"
      hash["branch"] = git_branch || "(none)"
    end

    hash
  end

  # Hash with tap cask renames.
  sig { returns(T::Hash[String, String]) }
  def cask_renames
    @cask_renames ||= if (rename_file = path/HOMEBREW_TAP_CASK_RENAMES_FILE).file?
      JSON.parse(rename_file.read)
    else
      {}
    end
  end

  # Mapping from new to old cask tokens. Reverse of {#cask_renames}.
  sig { returns(T::Hash[String, T::Array[String]]) }
  def cask_reverse_renames
    @cask_reverse_renames ||= cask_renames.each_with_object({}) do |(old_name, new_name), hash|
      hash[new_name] ||= []
      hash[new_name] << old_name
    end
  end

  # Hash with tap formula renames.
  sig { overridable.returns(T::Hash[String, String]) }
  def formula_renames
    @formula_renames ||= if (rename_file = path/HOMEBREW_TAP_FORMULA_RENAMES_FILE).file?
      JSON.parse(rename_file.read)
    else
      {}
    end
  end

  # Mapping from new to old formula names. Reverse of {#formula_renames}.
  sig { returns(T::Hash[String, T::Array[String]]) }
  def formula_reverse_renames
    @formula_reverse_renames ||= formula_renames.each_with_object({}) do |(old_name, new_name), hash|
      hash[new_name] ||= []
      hash[new_name] << old_name
    end
  end

  # Whether this tap says that every one of its bottles has an attestation.
  sig { returns(T::Boolean) }
  def attestations_required?
    (attestations_file = path/HOMEBREW_TAP_ATTESTATIONS_FILE).file? &&
      (JSON.parse(attestations_file.read, symbolize_names: true) in { required: true })
  rescue JSON::ParserError
    # A file that says nothing that can be read is one that does not say so.
    false
  end

  # Hash with tap migrations.
  sig { overridable.returns(T::Hash[String, String]) }
  def tap_migrations
    @tap_migrations ||= if (migration_file = path/HOMEBREW_TAP_MIGRATIONS_FILE).file?
      JSON.parse(migration_file.read)
    else
      {}
    end
  end

  # A migration can specify a full name, just the new tap or just the new name.
  sig { params(name: String, destination: String, cask: T::Boolean).returns([Tap, String]) }
  def migration_destination(name, destination, cask: false)
    package = if cask
      Tap.with_cask_token(destination)
    else
      Tap.with_formula_name(destination)
    end
    return package if package
    return [Tap.fetch(destination), name] if destination.include?("/")

    [self, destination]
  end

  sig { returns(T::Hash[String, T::Array[String]]) }
  def reverse_tap_migrations_renames
    @reverse_tap_migrations_renames ||= tap_migrations.each_with_object({}) do |(old_name, new_name), hash|
      # Only include renames:
      # + `homebrew/cask/water-buffalo`
      # - `homebrew/cask`
      next unless Utils.full_name?(new_name)

      hash[new_name] ||= []
      hash[new_name] << old_name
    end
  end

  # The old names a formula or cask had before getting migrated to the current tap.
  sig { params(current_tap: Tap, name_or_token: String, cask: T::Boolean).returns(T::Array[String]) }
  def self.tap_migration_oldnames(current_tap, name_or_token, cask: false)
    require "tab"

    key = "#{current_tap}/#{name_or_token}"

    Tap.each_with_object([]) do |tap, array|
      next unless (renames = tap.reverse_tap_migrations_renames[key])

      array.concat(renames.select do |oldname|
        next false if [".", ".."].include?(oldname) || !Utils.safe_filename?(oldname)

        if cask
          old_cask = Cask::Cask.new(oldname)
          next true unless old_cask.caskroom_path.directory?

          old_cask.tab.tap == tap
        else
          old_rack = HOMEBREW_CELLAR/oldname
          next true unless old_rack.directory?

          old_rack.subdirs.all? { |keg| Tab.for_keg(keg).tap == tap }
        end
      end)
    end
  end

  # Array with autobump names
  sig { overridable.returns(T::Array[String]) }
  def autobump
    return @autobump if @autobump

    autobump_packages = if core_cask_tap?
      Homebrew::API::Cask.all_casks
    elsif core_tap?
      Homebrew::API::Formula.all_formulae
    else
      {}
    end

    autobump = autobump_packages.select do |_, p|
      next if p["disabled"] && p["variations"].blank?
      next if p["variations"].present? && p["variations"].each_value.all? do |variation|
        variation.fetch("disabled", p["disabled"])
      end
      next if p["skip_livecheck"]

      p["autobump"] == true
    end.keys

    if autobump.blank?
      autobump = if (autobump_file = path/HOMEBREW_TAP_AUTOBUMP_FILE).file?
        autobump_file.readlines(chomp: true)
      else
        []
      end
    end

    @autobump = T.let(autobump, T.nilable(T::Array[String]))
    autobump
  end

  # Whether this {Tap} allows running bump commands on the given {Formula} or {Cask}.
  sig { params(formula_or_cask_name: String).returns(T::Boolean) }
  def allow_bump?(formula_or_cask_name)
    ENV["HOMEBREW_TEST_BOT_AUTOBUMP"].present? || !official? || autobump.exclude?(formula_or_cask_name)
  end

  # Hash with audit exceptions
  sig { overridable.returns(T::Hash[Symbol, T.untyped]) }
  def audit_exceptions
    @audit_exceptions ||= T.let(read_formula_list_directory("#{HOMEBREW_TAP_AUDIT_EXCEPTIONS_DIR}/*"),
                                T.nilable(T::Hash[Symbol, T.untyped]))
  end

  # Hash with style exceptions
  sig { overridable.returns(T::Hash[Symbol, T.untyped]) }
  def style_exceptions
    @style_exceptions ||= T.let(read_formula_list_directory("#{HOMEBREW_TAP_STYLE_EXCEPTIONS_DIR}/*"),
                                T.nilable(T::Hash[Symbol, T.untyped]))
  end

  # Array with synced versions formulae
  sig { overridable.returns(T::Array[T::Array[String]]) }
  def synced_versions_formulae
    @synced_versions_formulae ||= if (synced_file = path/HOMEBREW_TAP_SYNCED_VERSIONS_FORMULAE_FILE).file?
      JSON.parse(synced_file.read)
    else
      []
    end
  end

  # Array with formulae that should not be relocated to new /usr/local
  sig { overridable.returns(T::Array[String]) }
  def disabled_new_usr_local_relocation_formulae
    @disabled_new_usr_local_relocation_formulae ||= begin
      synced_file = path/HOMEBREW_TAP_DISABLED_NEW_USR_LOCAL_RELOCATION_FORMULAE_FILE
      synced_file.file? ? JSON.parse(synced_file.read) : []
    end
  end

  sig { returns(T::Boolean) }
  def should_report_analytics?
    installed? && !private?
  end

  sig { params(other: T.nilable(T.any(String, Tap))).returns(T::Boolean) }
  def ==(other)
    other = Tap.fetch(other) if other.is_a?(String)
    other.is_a?(self.class) && name == other.name
  end

  sig { returns(Integer) }
  def hash
    [self.class, name].hash
  end

  # All locally installed taps.
  #
  # @api public
  sig { returns(T::Array[Tap]) }
  def self.installed
    cache[:installed] ||= if HOMEBREW_TAP_DIRECTORY.directory?
      # Keep hidden-directory exclusion in sync with cmd/update.sh.
      HOMEBREW_TAP_DIRECTORY.glob("*")
                            .select(&:directory?)
                            .flat_map { it.glob("*").select(&:directory?) }
                            .filter_map { from_path(it) }
    else
      []
    end
  end

  # All locally installed and core taps. Core taps might not be installed locally when using the API.
  sig { returns(T::Array[Tap]) }
  def self.all
    cache[:all] ||= installed | core_taps
  end

  sig { returns(T::Array[Tap]) }
  def self.core_taps
    [CoreTap.instance, CoreCaskTap.instance].freeze
  end

  # Enumerate all available {Tap}s.
  #
  # @api public
  sig { override.params(block: T.nilable(T.proc.params(tap: Tap).void)).returns(T.any(T::Array[Tap], T::Enumerator[Tap])) }
  def self.each(&block)
    return to_enum unless block_given?

    if Homebrew::EnvConfig.no_install_from_api?
      installed.each(&block)
    else
      all.each(&block)
    end
  end

  # An array of official taps that have been manually untapped
  sig { returns(T::Array[String]) }
  def self.untapped_official_taps
    Homebrew::Settings.read(:untapped)&.split(";") || []
  end

  sig { overridable.params(file: Pathname).returns(String) }
  def formula_file_to_name(file)
    "#{name}/#{file.basename(file.extname)}"
  end

  sig { overridable.params(file: Pathname).returns(String) }
  def alias_file_to_name(file)
    "#{name}/#{file.basename}"
  end

  sig {
    overridable.params(list: Symbol, formula_or_cask: String, value: T.nilable(T.any(String, Version)))
               .returns(T.any(T::Boolean, String))
  }
  def audit_exception(list, formula_or_cask, value = nil)
    case entries = audit_exceptions[list]
    when Array
      entries.include?(formula_or_cask)
    when Hash
      entry = entries.fetch(formula_or_cask, false)
      return entry if value.blank?
      return entry.include?(value) if entry.is_a?(Array)

      entry == value
    else
      false
    end
  end

  sig { params(remote: T.nilable(String)).returns(T::Boolean) }
  def allowed_by_env?(remote: self.remote)
    allowed_taps = self.class.allowed_taps

    implicitly_trusted?(remote:) || allowed_taps.blank? ||
      allowed_taps.any? { |reference| matches_reference?(reference, remote:) }
  end

  sig { params(remote: T.nilable(String)).returns(T::Boolean) }
  def forbidden_by_env?(remote: self.remote)
    self.class.forbidden_taps.any? { |reference| matches_reference?(reference, remote:) }
  end

  # Explain why this tap cannot be used for installation under the configured tap policy.
  sig { params(remote: T.nilable(String)).returns(T.nilable(String)) }
  def installation_restriction(remote: self.remote)
    owner = Homebrew::EnvConfig.forbidden_owner
    reasons = []
    reasons << "was not allowed by #{owner} in `$HOMEBREW_ALLOWED_TAPS`" unless allowed_by_env?(remote:)
    reasons << "was forbidden by #{owner} in `$HOMEBREW_FORBIDDEN_TAPS`" if forbidden_by_env?(remote:)
    return if reasons.empty?

    contact = Homebrew::EnvConfig.forbidden_owner_contact.presence
    message = "#{reasons.join(" and\n")}."
    message << "\n#{contact}" if contact
    message
  end

  # Whether to implicitly allow/trust this tap as an official one without it appearing in an
  # allow/trust list. Only when its formulae come from the API or it is a Git checkout of an
  # official remote, so an official-named tap on an untrusted custom remote is not implicitly trusted.
  sig { overridable.params(remote: T.nilable(String)).returns(T::Boolean) }
  def implicitly_trusted?(remote: self.remote)
    official? && canonical_remote?(remote)
  end

  # Executable checkout files require the actual Git origin, including in API mode.
  sig { returns(T::Boolean) }
  def official_git_checkout?
    return false unless official?

    origin = git_repository.origin_url
    origin.present? && canonical_remote?(origin)
  end

  sig { overridable.params(remote: T.nilable(String)).returns(T::Boolean) }
  def canonical_remote?(remote = self.remote)
    remote.blank? || self.class.same_remote?(remote, default_remote)
  end

  PACKAGE_FILE_NAME_REGEX = %r{[^/]+\.(?:rb|jsonc)}
  private_constant :PACKAGE_FILE_NAME_REGEX

  ZERO_OR_MORE_SUBDIRECTORIES_REGEX = %r{(?:[^/]+/)*}
  private_constant :ZERO_OR_MORE_SUBDIRECTORIES_REGEX

  CASK_FILE_REGEX = %r{^Casks/#{ZERO_OR_MORE_SUBDIRECTORIES_REGEX.source}#{PACKAGE_FILE_NAME_REGEX.source}$}
  private_constant :CASK_FILE_REGEX

  alias eql? ==

  private

  sig { params(files: T::Array[Pathname]).returns(T::Hash[String, Pathname]) }
  def package_files_by_name(files)
    conflicts = Set.new
    paths = T.let({}, T::Hash[String, Pathname])
    files.each do |file|
      # If there's more than one file with the same basename: use the longer one to prioritise more specific results.
      basename = file.stem
      existing_file = paths[basename]
      conflicts << basename if existing_file && existing_file.extname != file.extname
      paths[basename] = file if existing_file.nil? || existing_file.to_s.length < file.to_s.length
    end
    return paths if conflicts.empty?

    # Keep unrelated lookups working and fail only when the conflicting name is requested.
    conflicts.each { |basename| paths.delete(basename) }
    paths.default_proc = lambda do |_, basename|
      raise "#{name}/#{basename} has both Ruby and JSONC definitions." if conflicts.include?(basename)
    end
    paths
  end

  sig { params(redirected_remote: String, redirect_target: Tap, renamed: T::Boolean).returns(T::Boolean) }
  def redirect_requires_trust?(redirected_remote, redirect_target, renamed:)
    if renamed
      # Resolve the current fetch URL: `remote` can be cached and Git can rewrite it with `insteadOf`.
      source_remote = Utils.popen_read("git", "-C", path, "remote", "get-url", "origin").chomp
      github_origin = source_remote.match?(%r{\Ahttps://(?:[^/@]+@)?github\.com(?::443)?/}i) ||
                      source_remote.match?(%r{\Assh://(?:[^/@]+@)?github\.com(?::22)?/}i) ||
                      source_remote.match?(%r{\A(?:[^/@]+@)?github\.com:}i)
      return true if !github_origin || official?
    end

    redirect_target.implicitly_trusted?(remote: redirected_remote) && (!official_git_checkout? || renamed)
  end

  sig {
    params(clone_target: T.nilable(T.any(Pathname, String)), requested_remote: String, custom_remote: T::Boolean)
      .void
  }
  def check_existing_remote(clone_target, requested_remote, custom_remote:)
    return if !installed? || custom_remote
    raise TapRemoteMismatchError.new(name, @remote, requested_remote) if clone_target && requested_remote != remote
    raise TapAlreadyTappedError, name unless shallow?
  end

  sig { void }
  def print_private_tap_advice
    return unless private?

    return if Utils.popen_read("git", "-C", path, "config", "--get", "credential.helper").present?

    $stderr.puts <<~EOS
      It looks like you tapped a private repository. To avoid entering your
      credentials each time you update, you can use git HTTP credential
      caching or issue the following command:
        cd #{path}
        git remote set-url origin git@github.com:#{full_name}.git
    EOS
  end

  sig { params(destination_tap: Tap, redirected_remote: String).returns(T::Boolean) }
  def redirect_inherits_trust?(destination_tap, redirected_remote)
    return false if Homebrew::Trust.trusted_tap?(self)

    return true if Homebrew::Trust.trusted_entries(:tap).any? do |reference|
      destination_tap.matches_reference?(reference, remote: redirected_remote)
    end

    [:formula, :cask, :command].any? do |type|
      Homebrew::Trust.trusted_entries(type).any? do |entry|
        reference = entry.rpartition("/").first
        reference == destination_tap.name ||
          destination_tap.matches_reference?(reference, remote: redirected_remote)
      end
    end
  end

  sig { void }
  def verify_tap!
    return if Homebrew::EnvConfig.developer?
    return if Readall.valid_tap?(
      self,
      aliases:       true,
      formula_files: formula_files.select { Homebrew::Trust.trusted_formula_file?(it) },
      cask_files:    cask_files.select { Homebrew::Trust.trusted_cask_file?(it) },
    )

    raise "Cannot tap #{name}: invalid syntax in tap!"
  end

  sig { params(clone_target: T.nilable(T.any(Pathname, String)), force: T::Boolean).returns(T.nilable(Pathname)) }
  def worktree_source_for_install(clone_target, force:)
    return if !core_tap? && !core_cask_tap?

    if core_tap? || clone_target.nil?
      worktree_source = worktree_source_tap_path_for(path: HOMEBREW_REPOSITORY)
    end
    return worktree_source if worktree_source || force || Homebrew::EnvConfig.no_install_from_api?

    odie "#{name} does not need to be tapped because Homebrew uses its API.\n" \
         "To edit its files locally, pass #{Formatter.option("--force")}."
  end

  sig { params(old_name: String, old_path: Pathname).void }
  def update_redirected_receipts(old_name, old_path)
    return if old_name == name

    require "cask/cask"
    require "cask/caskroom"
    require "formula"

    # Receipts naming the old tap stop installed casks seeing upgrades and
    # make `brew doctor` report installed formulae as untapped.
    [*Keg.all, *Cask::Caskroom.tokens].each do |keg_or_token|
      tab = (keg_or_token.is_a?(Keg) ? keg_or_token : Cask::Cask.new(keg_or_token)).tab
      next if tab.source["tap"] != old_name

      tab.tap = self
      tab.source["path"] = tab.source["path"]&.sub("#{old_path}/", "#{path}/")
      tab.write
    rescue => e
      opoo "Failed to update the receipt for #{keg_or_token}: #{e}"
    end
  end

  sig { params(source: Pathname, quiet_args: T::Array[String]).void }
  def add_tap_worktree(source, quiet_args)
    # Keep core and cask taps connected to the same local source checkout as brew.
    # Disable Git hooks as in `git_command!`.
    require "system_command"
    worktree_head = "HEAD"
    if SystemCommand.run(
      "git",
      args:         ["-c", "core.hooksPath=#{File::NULL}", "-C", source, "fetch",
                     *quiet_args, "origin", "HEAD"],
      env:          { "GIT_TERMINAL_PROMPT" => "0" },
      print_stderr: false,
    ).success?
      result = SystemCommand.run(
        "git", args:         ["-C", source, "rev-parse", "--verify", "FETCH_HEAD^{commit}"],
               print_stderr: false
      )
      if result.success? && (fetched_head = result.stdout.chomp.presence)
        worktree_head = fetched_head
      end
    end
    SystemCommand.safe_system "git", args: [
      "-c", "core.hooksPath=#{File::NULL}", "-C", source, "worktree", "add",
      *quiet_args, "--detach", path, worktree_head
    ]
  end

  sig { params(custom_remote: T::Boolean, clone_target: T.nilable(T.any(String, Pathname))).void }
  def check_tap_installation!(custom_remote:, clone_target:)
    if official? && DEPRECATED_OFFICIAL_TAPS.include?(repository)
      odie "#{name} was deprecated. This tap is now empty and all its contents were either deleted or migrated."
    elsif user == "caskroom" || name == "phinze/cask"
      new_repository = if repository == "cask"
        "cask"
      else
        "cask-#{repository}"
      end
      odie "#{name} was moved. Tap homebrew/#{new_repository} instead."
    end

    raise TapNoCustomRemoteError, name if custom_remote && clone_target.nil?
  end

  sig { params(requested_remote: String, quiet: T::Boolean).void }
  def fetch_existing_tap(requested_remote, quiet:)
    fix_remote_configuration(requested_remote:, quiet:) if requested_remote != remote

    config.delete(:forceautoupdate)

    args = ["fetch"]
    args << "--quiet" if quiet
    # Git throws an error when attempting to unshallow a full clone
    if shallow?
      $stderr.ohai "Unshallowing #{name}" unless quiet
      args << "--unshallow"
    end
    result = git_command!(args, chdir: path)
    update_remote_from_git_redirect!(result.stderr, quiet:)
  end

  sig { params(repository_path: Pathname).returns(T.nilable(Pathname)) }
  def source_tap_path(repository_path)
    candidate = repository_path/"Library/Taps/#{full_name.downcase}"
    candidate if (candidate/".git").exist?
  end

  sig { params(install: T::Boolean).void }
  def update_untapped_official_taps(install:)
    return unless official?

    untapped = self.class.untapped_official_taps
    if install
      untapped.delete(name)
    else
      return if untapped.include?(name)

      untapped << name
    end

    if untapped.empty?
      Homebrew::Settings.delete :untapped
    else
      Homebrew::Settings.write :untapped, untapped.join(";")
    end
  end

  sig { params(install: T::Boolean).void }
  def update_description_cache(install:)
    require "description_cache_store"

    if formula_names.present?
      CacheStoreDatabase.use(:descriptions) do |db|
        store = DescriptionCacheStore.new(T.cast(db, CacheStoreDatabase[String, T.anything]))
        if install
          store.update_from_formula_names!(formula_names)
        else
          store.delete_from_formula_names!(formula_names)
        end
      end
    end
    return if cask_tokens.empty?

    CacheStoreDatabase.use(:cask_descriptions) do |db|
      store = CaskDescriptionCacheStore.new(T.cast(db, CacheStoreDatabase[String, T.anything]))
      if install
        store.update_from_cask_tokens!(cask_tokens)
      else
        store.delete_from_cask_tokens!(cask_tokens)
      end
    end
  end

  sig { returns(Regexp) }
  def formula_file_regex
    @formula_file_regex ||= case formula_dir
    when path/"Formula"
      %r{^Formula/#{ZERO_OR_MORE_SUBDIRECTORIES_REGEX.source}#{PACKAGE_FILE_NAME_REGEX.source}$}o
    when path/"HomebrewFormula"
      %r{^HomebrewFormula/#{ZERO_OR_MORE_SUBDIRECTORIES_REGEX.source}#{PACKAGE_FILE_NAME_REGEX.source}$}o
    when path
      %r{^[^/]+\.rb$}
    else
      # Unreachable: `formula_dir` is always one of the `potential_formula_dirs` handled above.
      # simplecov:disable
      raise ArgumentError, "Unexpected formula_dir: #{formula_dir}"
      # simplecov:enable
    end
  end

  sig { params(directory: String).returns(T::Hash[Symbol, T.untyped]) }
  def read_formula_list_directory(directory)
    list = {}

    Pathname.glob(path/directory).each do |exception_file|
      list_name = exception_file.basename.to_s.chomp(".json").to_sym
      list_contents = begin
        JSON.parse exception_file.read
      rescue JSON::ParserError
        opoo "#{exception_file} contains invalid JSON"
        {}
      rescue Errno::ENOENT
        {}
      end

      next if list_contents.blank?

      list[list_name] = list_contents
    end

    list
  end
end
require "tap/abstract_core_tap"
require "tap/core_tap"
require "tap/core_cask_tap"
require "tap/tap_config"
