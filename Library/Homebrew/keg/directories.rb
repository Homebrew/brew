# typed: strict
# frozen_string_literal: true

class Keg
  # Locale-specific directories have the form `language[_territory][.codeset][@modifier]`
  LOCALEDIR_RX = %r{(?:locale|man)/(?:[a-z]{2}|C|POSIX)(?:_[A-Z]{2})?(?:\.[a-zA-Z\-0-9]+(?:@.+)?)?}
  INFOFILE_RX = %r{info/(?:[^.].*?\.info(?:\.gz)?|dir)$}

  # These paths relative to the keg's share directory should always be real
  # directories in the prefix, never symlinks.
  SHARE_PATHS = %w[
    aclocal cps doc info java locale man
    man/man1 man/man2 man/man3 man/man4
    man/man5 man/man6 man/man7 man/man8
    man/cat1 man/cat2 man/cat3 man/cat4
    man/cat5 man/cat6 man/cat7 man/cat8
    applications gnome gnome/help icons
    mime mime/packages mime-info pixmaps
    postgresql sounds
  ].freeze

  ELISP_EXTENSIONS = %w[.el .elc].freeze
  PYC_EXTENSIONS = %w[.pyc .pyo].freeze
  LIBTOOL_EXTENSIONS = %w[.la .lai].freeze

  KEEPME_FILE = ".keepme"

  # @param path if this is a file in a keg, returns the containing {Keg} object.
  sig { params(path: Pathname).returns(Keg) }
  def self.for(path)
    original_path = path
    raise Errno::ENOENT, original_path.to_s unless original_path.exist?

    real_cellar = HOMEBREW_CELLAR.realpath
    if (path = original_path.realpath)
      until path.root?
        return Keg.new(HOMEBREW_CELLAR/path.relative_path_from(real_cellar)) if path.parent.parent == real_cellar

        path = path.parent.realpath # realpath() prevents root? failing
      end
    end
    raise NotAKegError, "#{original_path} is not inside a keg"
  end

  sig { params(rack: Pathname).returns(T.nilable(Keg)) }
  def self.from_rack(rack)
    return unless rack.directory?

    kegs = rack.subdirs.map { |d| new(d) }
    kegs.find(&:linked?) || kegs.find(&:optlinked?) || kegs.max_by(&:scheme_and_version)
  end

  sig { returns(T::Array[Keg]) }
  def self.all
    Formula.racks.flat_map(&:subdirs).map { |d| new(d) }
  end

  sig { returns(T::Array[String]) }
  def self.keg_link_directories
    @keg_link_directories ||= T.let(%w[
      bin etc include lib sbin share var
    ].freeze, T.nilable(T::Array[String]))
  end

  sig { returns(T::Array[Pathname]) }
  def self.must_exist_subdirectories
    @must_exist_subdirectories ||= (keg_link_directories - %w[var] + %w[
      opt
      var/homebrew/linked
    ]).map { |dir| HOMEBREW_PREFIX/dir }.sort.uniq.freeze
  end

  # Formulae may also install symlinks into an existing libexec directory.
  sig { returns(T::Array[Pathname]) }
  def self.prefix_subdirectories
    must_exist_subdirectories + [HOMEBREW_PREFIX/"libexec"].select(&:directory?)
  end

  # Keep relatively in sync with
  # {https://github.com/Homebrew/install/blob/HEAD/install.sh}
  sig { returns(T::Array[Pathname]) }
  def self.must_exist_directories
    @must_exist_directories ||= (must_exist_subdirectories + [
      HOMEBREW_CELLAR,
    ].sort.uniq).freeze
  end

  # Keep relatively in sync with
  # {https://github.com/Homebrew/install/blob/HEAD/install.sh}
  sig { returns(T::Array[Pathname]) }
  def self.must_be_writable_directories
    @must_be_writable_directories ||= (%w[
      etc/bash_completion.d lib/cps lib/pkgconfig
      share/aclocal share/doc share/info share/locale share/man
      share/man/man1 share/man/man2 share/man/man3 share/man/man4
      share/man/man5 share/man/man6 share/man/man7 share/man/man8
      share/cps share/zsh share/zsh/site-functions
      share/fish share/fish/vendor_completions.d share/fish/vendor_functions.d
      share/pwsh share/pwsh/completions
      var/log
    ].map { |dir| HOMEBREW_PREFIX/dir } + prefix_subdirectories + [
      HOMEBREW_CACHE,
      HOMEBREW_CELLAR,
      HOMEBREW_LOCKS,
      HOMEBREW_LOGS,
      HOMEBREW_REPOSITORY,
      *HOMEBREW_PREFIX.glob("lib/python*/site-packages"),
    ]).sort.uniq.freeze
  end
end
