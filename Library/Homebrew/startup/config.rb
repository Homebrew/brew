# typed: strict
# frozen_string_literal: true

raise "HOMEBREW_BREW_FILE was not exported! Please call bin/brew directly!" unless ENV["HOMEBREW_BREW_FILE"]

# The path to the executable that should be used to run `brew`.
# Favour this instead of running `brew` and expecting it to be in the `PATH`.
# @api public
HOMEBREW_BREW_FILE = Pathname.new(ENV.fetch("HOMEBREW_BREW_FILE")).freeze

# Where Homebrew is installed and files are linked to.
# @api public
HOMEBREW_PREFIX = Pathname.new(ENV.fetch("HOMEBREW_PREFIX")).freeze

# Where Homebrew stores built formulae packages, linking (non-keg-only) ones
# back to `HOMEBREW_PREFIX`.
# @api public
HOMEBREW_CELLAR = Pathname.new(ENV.fetch("HOMEBREW_CELLAR")).freeze

# Where Homebrew downloads (bottles, source tarballs, casks etc.) are cached.
# @api public
HOMEBREW_CACHE = Pathname.new(ENV.fetch("HOMEBREW_CACHE")).freeze

# Where Homebrew stores temporary files.
# We use `/tmp` instead of `TMPDIR` because long paths break Unix domain
# sockets.
# @api public
HOMEBREW_TEMP = Pathname(ENV.fetch("HOMEBREW_TEMP")).then do |tmp|
  tmp.mkpath unless tmp.exist?
  tmp.realpath
end.freeze #: Pathname

# Where `.git` is found
HOMEBREW_REPOSITORY = Pathname.new(ENV.fetch("HOMEBREW_REPOSITORY")).freeze

# Where we store most of Homebrew, taps and various metadata
HOMEBREW_LIBRARY = Pathname.new(ENV.fetch("HOMEBREW_LIBRARY")).freeze

# Where shim scripts for various build and SCM tools are stored
HOMEBREW_SHIMS_PATH = (HOMEBREW_LIBRARY/"Homebrew/shims").freeze #: Pathname

# Where external data that has been incorporated into Homebrew is stored
HOMEBREW_DATA_PATH = Pathname.new(HOMEBREW_LIBRARY/"Homebrew/data").freeze

# Where we store symlinks to currently linked kegs
HOMEBREW_LINKED_KEGS = Pathname.new(HOMEBREW_PREFIX/"var/homebrew/linked").freeze

# Where we store symlinks to currently version-pinned kegs
HOMEBREW_PINNED_KEGS = Pathname.new(HOMEBREW_PREFIX/"var/homebrew/pinned").freeze

# Where we store symlinks to currently version-pinned casks
HOMEBREW_PINNED_CASKS = Pathname.new(HOMEBREW_PREFIX/"var/homebrew/pinned_casks").freeze

# Where we store lock files
HOMEBREW_LOCKS = Pathname.new(HOMEBREW_PREFIX/"var/homebrew/locks").freeze

# Where we store temporary cellar files that must be in the prefix
HOMEBREW_TEMP_CELLAR = Pathname.new(HOMEBREW_PREFIX/"var/homebrew/tmp/.cellar").freeze

# Where we store temporary cask files that must be in the prefix
HOMEBREW_TEMP_CASKROOM = Pathname.new(HOMEBREW_PREFIX/"var/homebrew/tmp/.caskroom").freeze

# Where we store Casks
HOMEBREW_CASKROOM = Pathname.new(ENV.fetch("HOMEBREW_CASKROOM")).freeze

# Where formulae installed via URL are cached
HOMEBREW_CACHE_FORMULA = Pathname.new(HOMEBREW_CACHE/"Formula").freeze

# Where build, postinstall and test logs of formulae are written to
HOMEBREW_LOGS = Pathname.new(File.expand_path(ENV.fetch("HOMEBREW_LOGS"))).freeze

# Where installed taps live
HOMEBREW_TAP_DIRECTORY = Pathname.new(HOMEBREW_LIBRARY/"Taps").freeze

# The Ruby path and args to use for forked Ruby calls
HOMEBREW_RUBY_EXEC_ARGS = [
  RUBY_PATH.to_s,
  ENV.fetch("HOMEBREW_RUBY_WARNINGS"),
  ENV.fetch("HOMEBREW_RUBY_DISABLE_OPTIONS"),
].freeze #: Array[String]

# Location for `brew alias` and `brew unalias` commands.
#
# Unix-Like systems store config in $HOME/.config whose location can be
# overridden by the XDG_CONFIG_HOME environment variable. Unfortunately
# Homebrew strictly filters environment variables in BuildEnvironment.
HOMEBREW_ALIASES = if (path = Pathname.new("~/.config/brew-aliases").expand_path).exist? ||
                      (path = Pathname.new("~/.brew-aliases").expand_path).exist?
  path.realpath
else
  path
end.freeze #: Pathname
