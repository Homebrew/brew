# typed: strict
# frozen_string_literal: true

class Sandbox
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

  # Landlock already permits stat(2) on paths whose contents are hidden.
  sig { params(_path: String).void }
  def allow_read_metadata(_path); end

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
    if [nil, :git].exclude?(except)
      raise ArgumentError, "Unknown home credential exception: #{except.inspect}"
    end

    require "trust"

    home = Pathname(Dir.home(ENV.fetch("USER"))).realpath
    readable_paths = required_read_paths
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
        allow_git_credential_links(home)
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

  private

  sig { params(home: Pathname).void }
  def allow_git_credential_links(home)
    GIT_CREDENTIAL_PATHS.each do |path|
      path = home/path
      allow_read(path:) if path.symlink? && path.file?
    end
  end

  sig { returns(T::Array[Pathname]) }
  def required_read_paths
    [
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
  end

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
