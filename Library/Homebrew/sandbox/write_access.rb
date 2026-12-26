# typed: strict
# frozen_string_literal: true

class Sandbox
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
end
