# typed: strict
# frozen_string_literal: true

require "etc"
require "io/console"
require "pty"
require "tempfile"
require "system_command"
require "exceptions"
require "mktemp"
require "utils/fork"
require "utils/output"

# Helper class for running a sub-process inside of a sandboxed environment.
class Sandbox
  include Utils::Output::Mixin
  extend Utils::Output::Mixin

  @tty_state = T.let(nil, T.nilable(String))

  # Privileged groups that are expected to be able to use a working sandbox.
  PRIVILEGED_GROUPS = %w[admin staff root wheel].freeze

  # Home-relative credential paths needed by Git downloads.
  GIT_CREDENTIAL_PATHS = %w[.ssh .gitconfig .git-credentials .config/gh .netrc].freeze
  private_constant :GIT_CREDENTIAL_PATHS

  # A read-only descriptor identifies Homebrew's sandbox across exec, without trusting ENV.
  INHERITANCE_FD = 198

  class SandboxPathFilter
    sig { returns(String) }
    attr_reader :path

    sig { returns(Symbol) }
    attr_reader :type

    sig { params(path: String, type: Symbol).void }
    def initialize(path:, type:)
      @path = T.let(path.freeze, String)
      @type = type
    end
  end
  private_constant :SandboxPathFilter

  class SandboxRule
    sig { returns(T::Boolean) }
    attr_reader :allow

    sig { returns(String) }
    attr_reader :operation

    sig { returns(T.nilable(SandboxPathFilter)) }
    attr_reader :filter

    sig { returns(T.nilable(String)) }
    attr_reader :modifier

    sig {
      params(allow: T::Boolean, operation: String, filter: T.nilable(SandboxPathFilter),
             modifier: T.nilable(String)).void
    }
    def initialize(allow:, operation:, filter:, modifier:)
      @allow = allow
      @operation = operation
      @filter = filter
      @modifier = modifier
    end
  end
  private_constant :SandboxRule

  # Configuration profile for a sandbox.
  class SandboxProfile
    sig { returns(T::Array[SandboxRule]) }
    attr_reader :rules

    sig { void }
    def initialize
      @rules = T.let([], T::Array[SandboxRule])
    end

    sig { params(rule: SandboxRule).void }
    def add_rule(rule)
      @rules << rule
    end
  end
  private_constant :SandboxProfile

  sig { returns(T::Boolean) }
  def self.available?
    false
  end

  sig { returns(T::Boolean) }
  def self.full_write_isolation? = true

  # Whether workers attempt to discard the parent's macOS privacy permissions.
  sig { returns(T::Boolean) }
  def self.disclaims_tcc_responsibility? = false

  # Whether Homebrew is itself running inside another sandbox, which would make
  # its own nested sandbox hang (macOS) or fail to start (Linux). Overridden
  # per-OS.
  sig { returns(T::Boolean) }
  def self.nested_sandbox? = false

  # Groups whose members are refused `$HOMEBREW_AVOID_NESTED_SANDBOXING`. Overridden per-OS.
  sig { returns(T::Array[String]) }
  def self.privileged_groups = PRIVILEGED_GROUPS

  # The group that prevents the current user from relying on an outer sandbox.
  sig { returns(T.nilable(String)) }
  def self.privileged_group
    privileged_groups.find do |name|
      group = Etc.getgrnam(name)
      group && Process.groups.include?(group.gid)
    rescue ArgumentError
      false
    end
  end

  # Skip Homebrew's own sandbox when it is opted into via
  # `$HOMEBREW_AVOID_NESTED_SANDBOXING` and already running inside another
  # sandbox. The skip is only supported for an unprivileged user in a custom
  # prefix; error out explaining why rather than silently sandboxing (and
  # hanging) when either is not the case.
  sig { returns(T::Boolean) }
  def self.avoid_nested_sandboxing?
    return false unless Homebrew::EnvConfig.avoid_nested_sandboxing?
    return false unless nested_sandbox?

    if Homebrew.default_prefix?
      odie "Refusing to skip the sandbox: `$HOMEBREW_AVOID_NESTED_SANDBOXING` is set " \
           "inside another sandbox but Homebrew is using its default prefix " \
           "(#{HOMEBREW_PREFIX}); this is only supported in a custom prefix."
    end

    if (group = privileged_group)
      odie "Refusing to skip the sandbox: `$HOMEBREW_AVOID_NESTED_SANDBOXING` is set " \
           "inside another sandbox but you are in the privileged `#{group}` " \
           "group; this is only supported for an unprivileged user."
    end

    true
  end

  sig { params(step: String, warn_without_sandbox: T::Boolean).returns(T::Boolean) }
  def self.use_for?(step, warn_without_sandbox: true)
    return false if inherited_sandbox?

    unless available?
      opoo_once "Sandbox unavailable: #{step} without sandboxing." if warn_without_sandbox
      return false
    end

    if avoid_nested_sandboxing?
      opoo_once "#{step.capitalize} without Homebrew's sandbox; relying on the outer sandbox." if warn_without_sandbox
      return false
    end

    true
  end

  sig {
    params(
      args:                 T.any(String, Pathname),
      step:                 String,
      warn_without_sandbox: T::Boolean,
      retain_tmp:           T::Boolean,
      debug:                T::Boolean,
      _block:               T.proc.params(sandbox: Sandbox).void,
    ).void
  }
  def self.run_or_fork(*args, step:, warn_without_sandbox: true, retain_tmp: false, debug: false, &_block)
    if use_for?(step, warn_without_sandbox:)
      sandbox = new
      yield sandbox
      sandbox.run(*args, retain_tmp:, debug:)
    else
      Utils.safe_fork { exec(*args) }
    end
  end

  sig { returns(T::Boolean) }
  def self.isolate_operation? = use_for?("processing downloaded files")

  # Only the sandbox launcher passes this descriptor to its child.
  sig { returns(T::Boolean) }
  def self.inherited_sandbox?
    return false unless File.identical?(IO.new(INHERITANCE_FD, autoclose: false), __FILE__)

    # Ordinary file permissions cannot establish sandbox confinement.
    # When they already deny writes, rely on the inherited descriptor instead.
    return true unless File.stat(HOMEBREW_BREW_FILE).writable?

    # Probe without creating, truncating or modifying the executable.
    File.open(HOMEBREW_BREW_FILE, File::WRONLY) do
      raise "Inherited sandbox permits writes to #{HOMEBREW_BREW_FILE}"
    end
  rescue Errno::EBADF
    false
  rescue Errno::EACCES, Errno::EPERM, Errno::EROFS
    true
  end

  # The child accepts structured arguments and returns JSON, never Ruby objects.
  sig {
    params(action: String, payload: String, read_paths: T::Array[Pathname], write_paths: T::Array[Pathname],
           temporary_directory: Pathname).returns(String)
  }
  def self.operation(action, payload, read_paths: [], write_paths: [], temporary_directory: HOMEBREW_TEMP)
    sandbox = for_operation(read_paths:, write_paths:)
    command = ruby_command("sandbox_operation.rb", action)
    sandbox.capture(
      command.fetch(0),
      args:                command.drop(1),
      input:               payload,
      env:                 { "HOMEBREW_BOOTSNAP_READONLY" => "1" },
      temporary_directory:,
    ).stdout
  end

  # Launch Homebrew's worker scripts with the same Ruby and library paths.
  sig { params(file: String, args: T.any(String, Pathname)).returns(T::Array[T.any(String, Pathname)]) }
  def self.ruby_command(file, *args)
    [*HOMEBREW_RUBY_EXEC_ARGS, "-I", $LOAD_PATH.join(File::PATH_SEPARATOR),
     "--", HOMEBREW_LIBRARY_PATH/file, *args]
  end

  sig {
    params(read_paths: T::Array[Pathname], write_paths: T::Array[Pathname], network_access: T::Boolean,
           home_read_exception: T.nilable(Symbol)).returns(Sandbox)
  }
  def self.for_operation(read_paths: [], write_paths: [], network_access: false, home_read_exception: nil)
    new.tap do |sandbox|
      sandbox.deny_read_home(except: home_read_exception)
      sandbox.deny_all_network unless network_access
      sandbox.allow_network(path: "/", type: :subpath) if network_access && home_read_exception == :git
      (read_paths | write_paths).each { |path| sandbox.allow_read(path:, type: :subpath) }
      write_paths.each { |path| sandbox.allow_write_path(path) }
      sandbox.deny_write_homebrew_repository
    end
  end

  sig {
    params(
      executable: T.any(String, Pathname), args: T::Array[T.any(String, Integer, Float, Pathname)],
      read_paths: T::Array[Pathname], write_paths: T::Array[Pathname],
      env: T::Hash[String, T.nilable(T.any(String, T::Boolean, PATH))], input: T.any(String, T::Array[String]),
      must_succeed: T::Boolean, print_stdout: T::Boolean, print_stderr: T::Boolean,
      chdir: T.nilable(T.any(String, Pathname))
    ).returns(SystemCommand::Result)
  }
  def self.capture(executable, args: [], read_paths: [], write_paths: [], env: {}, input: [],
                   must_succeed: true, print_stdout: false, print_stderr: true, chdir: nil)
    if isolate_operation?
      for_operation(read_paths:, write_paths:).capture(executable, args:, env:, input:, must_succeed:,
                                                      print_stdout:, print_stderr:, chdir:)
    else
      SystemCommand.run(executable, args:, env:, input:, must_succeed:, print_stdout:, print_stderr:, chdir:)
    end
  end

  # Landlock cannot protect `bin/brew` while allowing writes to `bin`, so a
  # sandboxed install hook could replace `brew` to persist into later commands.
  sig { params(block: T.proc.void).void }
  def self.with_preserved_brew_file(&block)
    return yield if full_write_isolation?

    brew_file = HOMEBREW_PREFIX/"bin/brew"
    File.open(brew_file.dirname) do |brew_directory|
      brew_directory_mode = brew_directory.stat.mode & 07777
      symlink = brew_file.symlink?
      contents = (symlink ? brew_file.readlink : brew_file.binread).to_s
      brew_file_mode = brew_file.lstat.mode & 07777

      begin
        yield
      ensure
        brew_directory.chmod brew_directory_mode
        if symlink && (!brew_file.symlink? || brew_file.readlink.to_s != contents)
          FileUtils.rm_rf brew_file
          brew_file.make_symlink contents
        elsif !symlink && (brew_file.symlink? || !brew_file.file? || brew_file.binread != contents ||
                           (brew_file.lstat.mode & 07777) != brew_file_mode)
          FileUtils.rm_rf brew_file
          brew_file.atomic_write contents
          brew_file.chmod brew_file_mode
        end
      end
    end
  end

  sig { void }
  def self.ensure_sandbox_available!
    return if available?

    raise failure_reason || "The sandbox is not available."
  end

  sig { returns(Symbol) }
  def self.state
    available? ? :available : :unavailable
  end

  sig { returns(T.nilable(String)) }
  def self.failure_reason
    return if state == :available

    "The sandbox is not available."
  end

  sig { void }
  def self.reset_state!; end

  sig { params(command: T.any(String, Pathname), writable_path: T.any(String, Pathname), deny_network: T::Boolean).void }
  def self.run_command(*command, writable_path:, deny_network: false)
    ensure_sandbox_available!

    writable_path = Pathname(writable_path).expand_path
    if !writable_path.directory? || !writable_path.writable?
      raise UsageError,
            "`#{writable_path}` is not a writable directory."
    end

    writable_path = writable_path.realpath
    sandbox = new
    sandbox.allow_write_temp_and_cache
    sandbox.allow_write_path writable_path
    sandbox.deny_read_home
    sandbox.deny_all_network if deny_network
    sandbox.run "/bin/sh", "-c", "cd \"$1\" && shift && exec \"$@\"", "brew-sandbox-exec", writable_path, *command
  end

  sig { returns(String) }
  def self.executable_name
    raise NotImplementedError, "Sandbox is not implemented for this OS."
  end

  sig { returns(::PATH) }
  def self.executable_candidate_paths
    executable_path = Pathname.new(executable_name)
    return PATH.new(executable_path.dirname) if executable_path.absolute?

    PATH.new(ORIGINAL_PATHS, ENV.fetch("PATH"), HOMEBREW_BREW_FILE.dirname)
  end

  sig { returns(T.nilable(Pathname)) }
  def self.executable
    executable_candidate_paths.each do |path|
      begin
        candidate = Pathname.new(File.expand_path(executable_name, path))
      rescue ArgumentError
        next
      end

      next if !candidate.file? || !candidate.executable?
      next unless executable_usable?(candidate)

      return candidate
    end

    nil
  end

  sig { returns(Pathname) }
  def self.executable!
    executable || raise("#{executable_name} is required to use the sandbox.")
  end

  sig { params(_candidate: Pathname).returns(T::Boolean) }
  def self.executable_usable?(_candidate)
    true
  end

  sig { returns(Integer) }
  def self.terminal_ioctl_request
    raise NotImplementedError, "Sandbox is not implemented for this OS."
  end

  # The terminal state to restore after a PTY passthrough. It cannot change
  # in the background while `brew` runs (each passthrough restores it), so
  # capture it once per process. `nil` when it cannot be captured.
  sig { returns(T.nilable(String)) }
  def self.tty_state
    @tty_state ||= Utils.popen_read("stty", "-g", in: :in).chomp
    @tty_state.presence
  end

  sig { void }
  def initialize
    @profile = T.let(SandboxProfile.new, SandboxProfile)
    @failed = T.let(false, T::Boolean)
    @logfile = T.let(nil, T.nilable(T.any(String, Pathname)))
    @start = T.let(nil, T.nilable(Time))
  end

  sig { params(file: T.any(String, Pathname)).void }
  def record_log(file)
    @logfile = file
  end

  sig {
    params(allow: T::Boolean, operation: String, filter: T.nilable(SandboxPathFilter),
           modifier: T.nilable(String)).void
  }
  def add_rule(allow:, operation:, filter: nil, modifier: nil)
    rule = SandboxRule.new(allow:, operation:, filter:, modifier:)
    @profile.add_rule(rule)
  end

  sig { params(path: T.any(String, Pathname), type: Symbol).void }
  def allow_read(path:, type: :literal)
    add_rule allow: true, operation: "file-read*", filter: path_filter(path, type)
  end

  sig { params(path: T.any(String, Pathname), no_sandbox: T::Boolean).void }
  def allow_process_exec(path, no_sandbox: false)
    modifier = "no-sandbox" if no_sandbox
    add_rule allow: true, operation: "process-exec", filter: path_filter(path, :literal), modifier:
  end

  sig { params(path: T.any(String, Pathname), type: Symbol).void }
  def deny_read(path:, type: :literal)
    add_rule allow: false, operation: "file-read*", filter: path_filter(path, type)
  end

  sig { params(path: T.any(String, Pathname)).void }
  def deny_read_path(path)
    deny_read path:, type: :subpath
  end

  # Explicit read restrictions on literal paths and subpaths.
  sig { returns(T::Array[String]) }
  def denied_read_paths
    profile.rules.filter_map do |rule|
      next if rule.allow || rule.operation != "file-read*" || rule.filter&.type == :regex

      rule.filter&.path
    end
  end

  sig { params(except: T.nilable(Symbol)).void }
  def deny_read_home(except: nil)
    if !except.nil? && except != :git
      raise ArgumentError, "Unknown home credential exception: #{except.inspect}"
    end

    require "trust"

    home = Pathname(Dir.home(ENV.fetch("USER"))).realpath
    readable_paths = [
      HOMEBREW_PREFIX,
      HOMEBREW_REPOSITORY,
      HOMEBREW_CACHE,
      HOMEBREW_LOGS,
      HOMEBREW_TEMP,
      ENV.fetch("GITHUB_WORKSPACE", nil),
      ENV.fetch("RUNNER_WORKSPACE", nil),
      ENV.fetch("RUNNER_TEMP", nil),
      Homebrew::Trust.trust_file,
      *home_write_paths.select { |path| File.exist?(path) },
    ].compact.flat_map do |path|
      path = Pathname(path)
      [path.expand_path, (path.realpath if path.exist?)].compact
    end
    if except == :git || readable_paths.any? { |path| path.ascend.include?(home) }
      # When credentials, Homebrew or CI need `$HOME` paths to stay readable, deny only
      # well-known credential and personal-data paths instead of enumerating all
      # of `$HOME`.
      [
        *GIT_CREDENTIAL_PATHS,
        ".aws",
        ".azure",
        ".boto",
        ".docker",
        ".config/fish",
        ".config/gcloud",
        ".config/huggingface",
        ".config/pip",
        ".config/pypoetry",
        ".config/rclone",
        ".config/containers/auth.json",
        ".config/composer/auth.json",
        ".config/sops/age/keys.txt",
        ".gnupg",
        ".gsutil",
        ".kube",
        ".npmrc",
        ".yarnrc",
        ".yarnrc.yml",
        ".pnpmrc",
        ".bunfig.toml",
        ".pypirc",
        ".pip",
        ".poetry",
        ".local/share/pypoetry",
        ".gem/credentials",
        ".bundle/config",
        ".cargo/credentials",
        ".cargo/credentials.toml",
        ".composer/auth.json",
        ".condarc",
        ".m2/settings.xml",
        ".gradle/gradle.properties",
        ".sbt/1.0/credentials.sbt",
        ".terraform.d/credentials.tfrc.json",
        ".pulumi/credentials.json",
        ".oci/config",
        ".huggingface/token",
        ".cache/huggingface/token",
        ".claude",
        ".claude.json",
        ".kiro",
        ".bash_login",
        ".bash_logout",
        ".bash_profile",
        ".bashrc",
        ".bash_history",
        ".profile",
        ".zlogin",
        ".zlogout",
        ".zprofile",
        ".zshenv",
        ".zshrc",
        ".zsh_history",
        ".python_history",
        ".mysql_history",
        ".psql_history",
        ".env",
        ".env.local",
        "Documents",
        "Movies",
        "Music",
        "Pictures",
        "Library/Keychains",
        "Library/Mobile Documents",
        "Library/CloudStorage",
        "Dropbox",
        "Google Drive",
        "OneDrive",
      ].each do |path|
        next if except == :git && GIT_CREDENTIAL_PATHS.include?(path)

        path = home/path
        next unless path.exist?

        path = path.realpath
        next unless path.ascend.include?(home)

        if (readable_path = readable_paths.find { |required_path| required_path.ascend.include?(path) })
          opoo <<~EOS
            The sandbox cannot prevent formulae from reading:
              #{path}
            because this required path is inside it:
              #{readable_path}
            Formulae may access personal data in this directory.
          EOS
          next
        end

        deny_read_path path
      rescue Errno::ENOENT
        nil
      end
      if except == :git
        GIT_CREDENTIAL_PATHS.each do |path|
          path = home/path
          allow_read(path:) if path.symlink? && path.file?
        end
      end
      return
    end

    deny_read_path home
  end

  sig { params(path: T.nilable(T.any(String, Pathname)), type: Symbol).void }
  def allow_read_if_exists(path:, type: :literal)
    return unless path
    return unless File.exist?(path)

    allow_read path:, type:
  end

  sig { params(path: T.any(String, Pathname), type: Symbol).void }
  def allow_write(path:, type: :literal)
    add_rule allow: true, operation: "file-write*", filter: path_filter(path, type)
    add_rule allow: true, operation: "file-write-setugid", filter: path_filter(path, type)
    add_rule allow: true, operation: "file-write-mode", filter: path_filter(path, type)
  end

  sig { params(path: T.any(String, Pathname), type: Symbol).void }
  def deny_write(path:, type: :literal)
    add_rule allow: false, operation: "file-write*", filter: path_filter(path, type)
  end

  sig { params(path: T.any(String, Pathname)).void }
  def allow_write_path(path)
    allow_write path:, type: :subpath
  end

  sig { params(path: T.nilable(T.any(String, Pathname))).void }
  def allow_write_path_if_exists(path)
    return unless path
    return unless File.exist?(path)

    allow_write_path path
  end

  sig { params(path: T.any(String, Pathname)).void }
  def deny_write_path(path)
    deny_write path:, type: :subpath
  end

  sig { void }
  def allow_write_system_temp
    allow_write_path HOMEBREW_TEMP
  end

  sig { void }
  def allow_write_temp_and_cache
    allow_write_system_temp
    allow_write_path HOMEBREW_CACHE
  end

  sig { params(network_access_allowed: T::Boolean).void }
  def add_install_hook_rules(network_access_allowed:)
    allow_write_temp_and_cache
    deny_write_homebrew_repository
    deny_read_home
    deny_all_network unless network_access_allowed
  end

  sig { void }
  def allow_cvs
    allow_write_path "#{Dir.home(ENV.fetch("USER"))}/.cvspass"
  end

  sig { void }
  def allow_fossil
    allow_write_path "#{Dir.home(ENV.fetch("USER"))}/.fossil"
    allow_write_path "#{Dir.home(ENV.fetch("USER"))}/.fossil-journal"
  end

  sig { params(formula: Formula).void }
  def allow_write_cellar(formula)
    allow_write_path formula.rack
    allow_write_path formula.etc
    allow_write_path formula.var
  end

  # Protect locks and the temporary Cellar so sandboxed steps cannot
  # disrupt other operations or plant kegs that `pour` moves into the Cellar.
  # Call this after `allow_write_cellar`: both paths are inside the
  # granted `var` tree and macOS applies the last matching rule.
  sig { void }
  def protect_homebrew_state
    deny_write_path HOMEBREW_TEMP_CELLAR
    # Landlock cannot exclude locks without preventing new directories under var.
    return unless self.class.full_write_isolation?

    deny_write_path HOMEBREW_LOCKS
    # Advisory locks can also be acquired through read-only descriptors.
    deny_read_path HOMEBREW_LOCKS
  end

  sig { void }
  def allow_write_xcode; end

  sig { params(formula: Formula).void }
  def allow_write_log(formula)
    allow_write_path formula.logs
  end

  sig { void }
  def deny_write_homebrew_repository
    deny_write path: HOMEBREW_BREW_FILE
    if expand_realpath(HOMEBREW_PREFIX).ascend.include?(expand_realpath(HOMEBREW_REPOSITORY))
      deny_write_path HOMEBREW_LIBRARY
      deny_write_path HOMEBREW_REPOSITORY/".git"
    else
      deny_write_path HOMEBREW_REPOSITORY
    end
  end

  sig { params(path: T.any(String, Pathname), type: Symbol).void }
  def allow_network(path:, type: :literal)
    add_rule allow: true, operation: "network*", filter: path_filter(path, type)
  end

  sig { void }
  def deny_all_network
    add_rule allow: false, operation: "network*"
  end

  # Capture a non-interactive command without a PTY or process-wide signal handlers.
  sig {
    params(
      executable: T.any(String, Pathname), args: T::Array[T.any(String, Integer, Float, Pathname)],
      env: T::Hash[String, T.nilable(T.any(String, T::Boolean, PATH))], input: T.any(String, T::Array[String]),
      must_succeed: T::Boolean, print_stdout: T.any(T::Boolean, Symbol), print_stderr: T.any(T::Boolean, Symbol),
      debug: T.nilable(T::Boolean), verbose: T.nilable(T::Boolean), secrets: T.any(String, T::Array[String]),
      chdir: T.nilable(T.any(String, Pathname)), timeout: T.nilable(T.any(Integer, Float)),
      temporary_directory: Pathname
    ).returns(SystemCommand::Result)
  }
  def capture(executable, args: [], env: {}, input: [], must_succeed: true, print_stdout: false, print_stderr: true,
              debug: nil, verbose: nil, secrets: [], chdir: nil, timeout: nil, temporary_directory: HOMEBREW_TEMP)
    require "extend/ENV"

    Dir.mktmpdir("homebrew-sandbox", temporary_directory) do |tmpdir|
      env = ENV.sensitive_environment
               .transform_values { nil }
               .merge("HOME" => tmpdir)
               .merge(env)
               .merge(sandbox_environment(tmpdir))
      sandbox_executable, *sandbox_args = sandbox_command([executable, *args.map(&:to_s)], tmpdir)
      raise "Missing sandbox command" unless sandbox_executable

      command = SystemCommand.new(sandbox_executable, args: sandbox_args, env:, input:, must_succeed:,
                                  print_stdout:, print_stderr:,
                                  debug:, verbose:, secrets:, chdir: chdir || tmpdir, timeout:)
      command.sandbox = self if apply_before_exec?
      File.open(__FILE__) do |inheritance|
        command.sandbox_inheritance = inheritance
        command.run!
      end
    end
  ensure
    cleanup_sandbox
  end

  # Only called in a forked child immediately before exec on Linux.
  sig { void }
  def apply!; end

  sig { returns(T::Boolean) }
  def apply_before_exec? = false

  sig { void }
  def cleanup_sandbox; end

  sig {
    params(
      args:                  T.any(String, Pathname),
      passthrough_stdin:     T::Boolean,
      child_message_handler: T.nilable(T.proc.params(message: String).returns(T.nilable(String))),
      retain_tmp:            T::Boolean,
      debug:                 T::Boolean,
    ).void
  }
  def run(*args, passthrough_stdin: true, child_message_handler: nil, retain_tmp: false, debug: false)
    Mktemp.new("sandbox", retain: retain_tmp, compact: true).run(chdir: false) do |staging|
      temporary = staging.tmpdir
      raise "Sandbox temporary directory is unexpectedly unset." if temporary.nil?

      tmpdir = temporary.to_s
      env = sandbox_environment(tmpdir)
      @start = T.let(Time.now, T.nilable(Time))

      begin
        command = sandbox_command(args, tmpdir)
        with_pty(passthrough_stdin:) do |controller, worker|
          Utils.safe_fork(directory: tmpdir, yield_parent: true, child_message_handler:) do |error_pipe|
            if error_pipe
              exec_in_pty(command, env, tmpdir, controller, worker)
            else
              # Parent side
              worker.close
            end
          end
        rescue ChildProcessError => e
          raise ErrorDuringExecution.new(command, status: e.status)
        end
      # Preserve temporary files for debugging, including interrupted commands.
      rescue StandardError, SignalException
        staging.retain! if debug
        @failed = true
        raise
      ensure
        record_sandbox_log
      end
    end
  ensure
    cleanup_sandbox
  end

  # Start sandbox in a pseudoterminal to prevent access of the parent terminal.
  sig { params(passthrough_stdin: T::Boolean, block: T.proc.params(controller: IO, worker: IO).void).void }
  def with_pty(passthrough_stdin:, &block)
    PTY.open do |controller, worker|
      # Set the PTY's window size to match the parent terminal.
      # Some formula tests are sensitive to the terminal size and fail if this is not set.
      winch = proc do |_sig|
        controller.winsize = if $stdout.tty?
          # We can only use IO#winsize if the IO object is a TTY.
          $stdout.winsize
        else
          # Otherwise, default to tput, if available.
          # This relies on ncurses rather than the system's ioctl.
          [Utils.popen_read("tput", "lines").to_i, Utils.popen_read("tput", "cols").to_i]
        end
      end
      if $stdin.tty? && passthrough_stdin
        # If stdin is a TTY, set it to a raw, passthrough mode while we
        # copy the input/output of the process spawned in the PTY, then
        # restore its original state afterwards. Keep `opost` set, unlike
        # `IO#raw`: clearing it stops LF -> CRLF translation for the whole
        # terminal, so anything written outside the PTY meanwhile (e.g.
        # our own `$stdout` when piped) renders staircased — and set the
        # mode in one `stty` call so there is no window where `opost` is
        # clear.
        begin
          # Ignore SIGTTOU as setting raw mode will hang if the process is in the background.
          old_ttou = trap(:TTOU, "IGNORE")
          tty_state = Sandbox.tty_state
          begin
            # `-echo` matches `IO#raw`; `stty raw` alone leaves echo on.
            Utils.popen_read("stty", "raw", "-echo", "opost", in: :in) if tty_state
            write_to_pty(controller, worker, winch, passthrough_stdin:, &block)
          ensure
            Utils.popen_read("stty", tty_state, in: :in) if tty_state
          end
        ensure
          trap(:TTOU, old_ttou)
        end
      else
        write_to_pty(controller, worker, winch, passthrough_stdin:, &block)
      end
    end
  end

  sig {
    params(command: T::Array[T.any(String, Pathname)], env: T::Hash[String, String],
           tmpdir: String, controller: IO, worker: IO)
      .void
  }
  def exec_in_pty(command, env, tmpdir, controller, worker)
    # Child side
    Process.setsid
    controller.close
    worker.ioctl(self.class.terminal_ioctl_request, 0) # Make this the controlling terminal.

    ensure_child_tty_available

    # Move into a non-denied directory before `exec` so subsequent
    # `getcwd(3)` calls (which walk every parent) never cross a
    # `deny_read_home` path inherited from the caller's CWD.
    Dir.chdir(tmpdir)

    worker.close_on_exec = true
    apply!
    # Map the terminal and inheritance descriptor into the sandboxed child.
    File.open(__FILE__) do |inheritance|
      exec(env, *command, INHERITANCE_FD => inheritance, in: worker, out: worker, err: worker)
    end
  end

  sig {
    params(controller: IO, worker: IO, winch: T.proc.params(signal: T.nilable(Integer)).void, passthrough_stdin: T::Boolean,
           _block: T.proc.params(controller: IO, worker: IO).void)
      .void
  }
  def write_to_pty(controller, worker, winch, passthrough_stdin:, &_block)
    # Don't hang if stdin is not able to be used - throw EIO instead.
    old_ttin = trap(:TTIN, "IGNORE")

    # Update the window size whenever the parent terminal's window size changes.
    old_winch = trap(:WINCH, &winch)
    winch.call(nil)

    if passthrough_stdin
      stdin_thread = Thread.new do
        IO.copy_stream($stdin, controller)
      rescue Errno::EIO
        # stdin is unavailable - move on.
      end
    end

    stdout_thread = Thread.new do
      copy_pty_output(controller)
    end

    yield controller, worker
  ensure
    stdin_thread&.kill
    stdout_thread&.kill
    trap(:TTIN, old_ttin)
    trap(:WINCH, old_winch)
  end

  # @api private
  sig { params(path: T.any(String, Pathname), type: Symbol).returns(SandboxPathFilter) }
  def path_filter(path, type)
    # Any character is allowed: the OS-specific renderer quotes paths safely
    # (the seatbelt renderer escapes the `"` and `\` string delimiters; the
    # Linux sandbox passes each path as a separate argument), so even paths
    # with spaces, parentheses, quotes, backslashes or newlines are expressible.
    filter_path = case type
    when :regex   then path.to_s
    when :subpath, :literal
      expand_realpath(Pathname.new(path)).to_s
    else raise ArgumentError, "Invalid path filter type: #{type}"
    end

    SandboxPathFilter.new(path: filter_path, type:)
  end

  sig { returns(SandboxProfile) }
  attr_reader :profile

  sig { params(controller: IO).void }
  def copy_pty_output(controller)
    controller.each_char { |c| print(c) }
  rescue Errno::EIO
    # Linux marks a PTY as an I/O error when its peer closes, so treat this as EOF:
    # https://github.com/torvalds/linux/blob/master/drivers/tty/pty.c
  end

  private

  sig { returns(T::Boolean) }
  attr_reader :failed

  sig { returns(T.nilable(T.any(String, Pathname))) }
  attr_reader :logfile

  sig { returns(T.nilable(Time)) }
  attr_reader :start

  # Home directories a build needs to write to, and so must also read;
  # overridden per-OS (e.g. the Xcode directories on macOS).
  sig { returns(T::Array[String]) }
  def home_write_paths = []

  sig { params(tmpdir: String).returns(T::Hash[String, String]) }
  def sandbox_environment(tmpdir)
    allow_read path: tmpdir, type: :subpath
    allow_write_path(tmpdir)
    allow_network path: tmpdir, type: :subpath
    { "HOMEBREW_TEMP" => tmpdir, "TMPDIR" => tmpdir, "TEMP" => tmpdir, "TMP" => tmpdir }
  end

  sig { params(_args: T::Array[T.any(String, Pathname)], _tmpdir: String).returns(T::Array[T.any(String, Pathname)]) }
  def sandbox_command(_args, _tmpdir)
    raise NotImplementedError, "Sandbox is not implemented for this OS."
  end

  sig { void }
  def ensure_child_tty_available; end

  sig { void }
  def record_sandbox_log; end

  sig { params(path: Pathname).returns(Pathname) }
  def expand_realpath(path)
    raise unless path.absolute?

    if path.exist?
      path.realpath
    else
      expand_realpath(path.parent)/path.basename
    end
  end
end

require "extend/os/sandbox"
