# typed: strict
# frozen_string_literal: true

require "system_command"
require "utils/interrupts"

require "cacheable"
require "keg_relocate"
require "language/python"
require "lock_file"
require "pkg_version"
require "utils/output"
require "utils/path"

# Installation prefix of a formula.
class Keg
  extend T::Generic
  extend Cacheable
  include Utils::Output::Mixin
  include Utils::Path

  @must_exist_subdirectories = T.let(nil, T.nilable(T::Array[Pathname]))
  @must_exist_directories = T.let(nil, T.nilable(T::Array[Pathname]))
  @must_be_writable_directories = T.let(nil, T.nilable(T::Array[Pathname]))

  Cache = type_template { { fixed: T::Hash[Symbol, T.untyped] } }

  # Error for when a keg is already linked.
  class AlreadyLinkedError < RuntimeError
    sig { params(keg: Keg).void }
    def initialize(keg)
      super <<~EOS
        Cannot link #{keg.name}
        Another version is already linked: #{Utils::Path.resolved_path(keg.linked_keg_record)}
      EOS
    end
  end

  # Error for when a keg cannot be linked.
  class LinkError < RuntimeError
    sig { returns(Keg) }
    attr_reader :keg

    sig { returns(Pathname) }
    attr_reader :src, :dst

    sig { params(keg: Keg, src: Pathname, dst: Pathname, cause: Exception).void }
    def initialize(keg, src, dst, cause)
      @src = src
      @dst = dst
      @keg = keg
      @cause = cause
      super(cause.message)
      set_backtrace(cause.backtrace)
    end
  end

  # Error for when a file already exists or belongs to another keg.
  class ConflictError < LinkError
    sig { returns(String) }
    def suggestion
      conflict = Keg.for(dst)
    rescue NotAKegError, Errno::ENOENT
      "already exists.\nBefore overwriting it, check what installed it and which files would be deleted.\n"
    else
      <<~EOS
        is a symlink belonging to #{conflict.name}. You can unlink it:
          brew unlink #{conflict.name}
      EOS
    end

    sig { returns(String) }
    def to_s
      s = []
      s << "Could not symlink #{src}"
      s << "Target #{dst}" << suggestion
      s << <<~EOS
        To list all files that would be deleted, run:
          brew link --overwrite #{keg.name} --dry-run

        To force the link and overwrite all conflicting files, run:
          brew link --overwrite #{keg.name}
      EOS
      s.join("\n")
    end
  end

  # Error for when a directory is not writable.
  class DirectoryNotWritableError < LinkError
    sig { returns(String) }
    def to_s
      <<~EOS
        Could not symlink #{src}
        #{dst.dirname} is not writable.
      EOS
    end
  end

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

  sig { returns(String) }
  attr_reader :name

  sig { returns(Pathname) }
  attr_reader :path, :linked_keg_record, :opt_record

  protected :path

  extend Forwardable

  delegate [:abv, :disk_usage, :directory?, :exist?, :join, :find] => :path

  sig { returns(String) }
  def to_path = path.to_path

  sig { returns(Integer) }
  def hash = path.hash

  sig { params(other: T.any(String, Pathname)).returns(Pathname) }
  def /(other) = path/other

  sig { params(new_path: Pathname).returns(Integer) }
  def rename(new_path) = path.rename(new_path.to_s)

  sig { params(path: Pathname).void }
  def initialize(path)
    path = resolved_path(path) if path.to_s.start_with?("#{HOMEBREW_PREFIX}/opt/")
    raise "#{path} is not a valid keg" if path.parent.parent.realpath != HOMEBREW_CELLAR.realpath
    raise "#{path} is not a directory" unless path.directory?

    @path = path
    @name = T.let(path.parent.basename.to_s, String)
    linked_keg_record = HOMEBREW_LINKED_KEGS/name
    @linked_keg_record = T.let(linked_keg_record, Pathname)
    opt_record = HOMEBREW_PREFIX/"opt/#{name}"
    @opt_record = T.let(opt_record, Pathname)
    @oldname_opt_records = T.let([], T::Array[Pathname])
    @require_relocation = T.let(false, T::Boolean)
    @overwritten_cask_symlinks = T.let({}, T::Hash[Pathname, [String, Pathname]])
    @cask_symlink_tokens = T.let(nil, T.nilable(T::Hash[Pathname, String]))
  end

  sig { returns(Pathname) }
  def rack
    path.parent
  end

  sig { returns(String) }
  def to_s = path.to_s

  sig { returns(String) }
  def inspect
    "#<#{self.class.name}:#{path}>"
  end

  sig { params(other: T.anything).returns(T::Boolean) }
  def ==(other)
    case other
    when Keg
      instance_of?(other.class) && path == other.path
    else
      false
    end
  end
  alias eql? ==

  sig { returns(T::Boolean) }
  def empty_installation?
    Pathname.glob("#{path}/*") do |file|
      return false if file.directory? && file.children.any? { |child| child.basename.to_s != ".DS_Store" }

      basename = file.basename.to_s

      require "metafiles"
      next if Metafiles.copy?(basename)
      next if %w[.DS_Store INSTALL_RECEIPT.json].include?(basename)

      return false
    end

    true
  end

  sig { returns(T::Boolean) }
  def require_relocation? = @require_relocation

  sig { void }
  def require_relocation!
    @require_relocation = true
  end

  sig { returns(T::Boolean) }
  def linked?
    linked_keg_record.symlink? &&
      linked_keg_record.directory? &&
      path == resolved_path(linked_keg_record)
  end

  sig { void }
  def remove_linked_keg_record
    linked_keg_record.unlink
    rmdir_if_possible(linked_keg_record.parent)
  end

  sig { returns(T::Boolean) }
  def optlinked?
    opt_record.symlink? && path == resolved_path(opt_record)
  end

  sig { params(versioned_aliases: T::Array[String]).void }
  def remove_old_aliases(versioned_aliases: aliases)
    opt = opt_record.parent
    linkedkegs = linked_keg_record.parent

    if (tap = tab.tap)
      bad_tap_opt = opt/tap.user
      FileUtils.rm_rf bad_tap_opt if !bad_tap_opt.symlink? && bad_tap_opt.directory?
    end

    aliases.each do |a|
      # versioned aliases are handled below
      next if a.match?(/.+@./)

      remove_alias_symlink(opt/a, opt_record)
      remove_alias_symlink(linkedkegs/a, linked_keg_record)
    end

    Pathname.glob("#{opt_record}@*").each do |link|
      name = link.basename.to_s
      # Keep an alias this keg owns while its target is still installed.
      # A link that pointed at this keg is removed once that keg is gone.
      next if versioned_aliases.include?(name) && link.exist?

      remove_alias_symlink(link, rack, match_parent: true)
      remove_alias_symlink(linkedkegs/name, rack, match_parent: true)
    end
  end

  sig { void }
  def remove_opt_record
    opt_record.unlink
    rmdir_if_possible(opt_record.parent)
  end

  sig { params(raise_failures: T::Boolean, dry_run: T::Boolean).void }
  def uninstall(raise_failures: false, dry_run: false)
    return if dry_run

    CacheStoreDatabase.use(:linkage) do |db|
      break unless db.created?

      LinkageCacheStore.new(path.to_s,
                            T.cast(db,
                                   CacheStoreDatabase[String, T::Hash[T.any(String, Symbol), T.anything]])).delete!
    end

    # Capture these before we delete the Tab.
    versioned_aliases = rack.subdirs.flat_map { |keg| Keg.new(keg).aliases }
    FileUtils.rm_r(path)
    rmdir_if_possible(path.parent)
    remove_opt_record if optlinked?
    remove_linked_keg_record if linked?
    remove_old_aliases(versioned_aliases:)
    remove_oldname_opt_records
  rescue Errno::EACCES, Errno::ENOTEMPTY
    raise if raise_failures

    odie <<~EOS
      Could not remove #{name} keg! Do so manually:
        sudo rm -rf #{path}
    EOS
  end

  sig { void }
  def ignore_interrupts_and_uninstall!
    Utils::Interrupts.ignore do
      uninstall
    end
  end

  sig { params(verbose: T::Boolean, dry_run: T::Boolean).returns(Integer) }
  def unlink(verbose: false, dry_run: false)
    ObserverPathnameExtension.reset_counts!

    dirs = []

    keg_directories = self.class.keg_link_directories.map { |d| path/d }.select(&:exist?)

    keg_directories.each do |dir|
      dir.find do |src|
        dst = HOMEBREW_PREFIX + relative_path_from(src, path)
        dst.extend(ObserverPathnameExtension)

        unless dst.symlink?
          dirs << dst if dst.directory?
          next
        end

        # check whether the file to be unlinked is from the current keg first
        next if src != resolved_path(dst)

        if dry_run
          puts dst
          Find.prune if src.directory?
          next
        end

        if dst.to_s.match?(INFOFILE_RX)
          Utils::Path.uninstall_info(dst, verbose: ObserverPathnameExtension.verbose?)
        end
        dst.unlink
        Find.prune if src.directory?
      end
    end

    unless dry_run
      remove_old_aliases
      remove_linked_keg_record if linked?
      (dirs - self.class.must_exist_subdirectories).reverse_each { |dir| rmdir_if_possible(dir) }
    end

    ObserverPathnameExtension.n
  end

  sig { params(_block: T.proc.void).void }
  def lock(&_block)
    FormulaLock.new(name).with_lock do
      oldname_locks = oldname_opt_records.map do |record|
        FormulaLock.new(record.basename.to_s)
      end
      oldname_locks.each(&:lock)
      yield
    ensure
      oldname_locks&.each(&:unlock)
    end
  end

  sig { params(shell: Symbol).returns(T::Boolean) }
  def completion_installed?(shell)
    dir = case shell
    when :bash then path/"etc/bash_completion.d"
    when :fish then path/"share/fish/vendor_completions.d"
    when :zsh
      dir = path/"share/zsh/site-functions"
      dir if dir.directory? && dir.children.any? { |f| f.basename.to_s.start_with?("_") }
    when :pwsh then path/"share/pwsh/completions"
    end
    !dir.nil? && dir.directory? && !dir.children.empty?
  end

  sig { params(shell: Symbol).returns(T::Boolean) }
  def functions_installed?(shell)
    case shell
    when :fish
      dir = path/"share/fish/vendor_functions.d"
      dir.directory? && !dir.children.empty?
    when :zsh
      # Check for non completion functions (i.e. files not started with an underscore),
      # since those can be checked separately
      dir = path/"share/zsh/site-functions"
      dir.directory? && dir.children.any? { |f| !f.basename.to_s.start_with?("_") }
    else
      false
    end
  end

  sig { returns(T::Boolean) }
  def plist_installed?
    !Dir["#{path}/*.plist"].empty?
  end

  sig { returns(T::Array[Pathname]) }
  def apps
    app_prefix = optlinked? ? opt_record : path
    Pathname.glob("#{app_prefix}/{,libexec/}*.app")
  end

  sig { returns(T::Boolean) }
  def elisp_installed?
    return false unless (path/"share/emacs/site-lisp"/name).exist?

    (path/"share/emacs/site-lisp"/name).children.any? { |f| ELISP_EXTENSIONS.include? f.extname }
  end

  sig { returns(PkgVersion) }
  def version
    PkgVersion.parse(path.basename.to_s)
  end

  sig { returns(Integer) }
  def version_scheme
    @version_scheme ||= T.let(tab.version_scheme, T.nilable(Integer))
  end

  # For ordering kegs by version with `.sort_by`, `.max_by`, etc.
  # @see Formula.version_scheme
  sig { returns([Integer, PkgVersion]) }
  def scheme_and_version
    [version_scheme, version]
  end

  sig { returns(Formula) }
  def to_formula
    Formulary.current_from_keg(self)
  end

  # Whether neither the API nor any tap provides this keg's formula any more,
  # e.g. because it was removed from its tap or installed from a local file.
  sig { returns(T::Boolean) }
  def deleted_formula?
    tap = tab.tap
    tap_keg_name = tap ? "#{tap}/#{name}" : name

    [
      Formulary::FromAPILoader,
      Formulary::FromTapLoader,
      Formulary::FromNameLoader,
    ].none? do |loader_class|
      loader = begin
        loader_class.try_new(tap_keg_name, warn: false)
      rescue TapFormulaAmbiguityError => e
        e.loaders.first
      end

      loader.instance_of?(Formulary::FromTapLoader) ? loader.path.exist? : loader.present?
    end
  end

  sig { returns(T::Array[Pathname]) }
  def oldname_opt_records
    return @oldname_opt_records unless @oldname_opt_records.empty?

    @oldname_opt_records = if (opt_dir = HOMEBREW_PREFIX/"opt").directory?
      opt_dir.subdirs.select do |dir|
        dir.symlink? && dir != opt_record && path.parent == resolved_path(dir).parent
      end
    else
      []
    end
  end

  sig { params(verbose: T::Boolean, dry_run: T::Boolean, overwrite: T::Boolean).returns(Integer) }
  def link(verbose: false, dry_run: false, overwrite: false)
    raise AlreadyLinkedError, self if linked_keg_record.directory?

    ObserverPathnameExtension.reset_counts!

    optlink(verbose:, dry_run:, overwrite:) unless dry_run

    # Anything needed in the main tree has to be explicitly linked into these
    # dirs but not everything needs to be in the main tree.
    link_dir("etc", verbose:, dry_run:, overwrite:) { :mkpath }
    link_dir("bin", verbose:, dry_run:, overwrite:) { :skip_dir }
    link_dir("sbin", verbose:, dry_run:, overwrite:) { :skip_dir }
    link_dir("include", verbose:, dry_run:, overwrite:) do |relative_path|
      case relative_path.to_s
      when /^postgresql@\d+/
        :mkpath
      else
        :link
      end
    end

    link_dir("share", verbose:, dry_run:, overwrite:) do |relative_path|
      case relative_path.to_s
      when INFOFILE_RX then :info
      when "locale/locale.alias",
           %r{^icons/.*/icon-theme\.cache$}
        :skip_file
      when LOCALEDIR_RX,
           %r{^icons/}, # all icons subfolders should also mkpath
           /^zsh/,
           /^fish/,
           /^pwsh/,
           %r{^lua/}, #  Lua, Lua51, Lua53 all need the same handling.
           %r{^guile/},
           /^postgresql@\d+/,
           /^pypy/,
           *SHARE_PATHS
        :mkpath
      else
        :link
      end
    end

    link_dir("lib", verbose:, dry_run:, overwrite:) do |relative_path|
      case relative_path.to_s
      when "charset.alias"
        :skip_file
      when "cps",       # Common Package Specification database gets explicitly created
           "pkgconfig", # pkg-config database gets explicitly created
           "cmake",     # cmake database gets explicitly created
           "dtrace",    # lib/language folders also get explicitly created
           /^gdk-pixbuf/,
           "ghc",
           /^gio/,
           /^lua/,
           /^mecab/,
           /^node/,
           /^ocaml/,
           /^perl5/,
           "php",
           /^postgresql@\d+/,
           /^pypy/,
           /^python[23]\.\d+/,
           /^R/,
           /^ruby/
        :mkpath
      else
        # Everything else is symlinked to the Cellar
        :link
      end
    end

    link_dir("Frameworks", verbose:, dry_run:, overwrite:) do |relative_path|
      # Frameworks contain symlinks pointing into a subdir, so we have to use
      # the :link strategy. However, for Foo.framework and
      # Foo.framework/Versions we have to use :mkpath so that multiple formulae
      # can link their versions into it and `brew [un]link` works.
      if relative_path.to_s.match?(%r{[^/]*\.framework(/Versions)?$})
        :mkpath
      else
        :link
      end
    end
    make_relative_symlink(linked_keg_record, path, verbose:, dry_run:, overwrite:) unless dry_run
    @overwritten_cask_symlinks.group_by { |_, (cask_token, _)| cask_token }.each do |cask_token, symlinks|
      symlink_paths = symlinks.map(&:first).join("\n  ")
      opoo <<~EOS
        Overwrote symlinks from the #{cask_token} cask:
          #{symlink_paths}
        To restore them, run:
          brew unlink --formula #{name} && brew link --cask #{cask_token}
      EOS
    end
  rescue => e
    raise if dry_run || e.is_a?(AlreadyLinkedError)

    unlink(verbose:)
    @overwritten_cask_symlinks.each do |dst, (_, source)|
      dst.dirname.mkpath
      FileUtils.ln_sf(source, dst)
    end
    raise
  else
    ObserverPathnameExtension.n
  ensure
    @overwritten_cask_symlinks.clear
    @cask_symlink_tokens = nil
  end

  sig { void }
  def prepare_debug_symbols; end

  sig { void }
  def consistent_reproducible_symlink_permissions!; end

  sig { void }
  def remove_oldname_opt_records
    oldname_opt_records.reject! do |record|
      next false if resolved_path(record) != path

      record.unlink
      rmdir_if_possible(record.parent)
      true
    end
  end

  sig { returns(Tab) }
  def tab
    Tab.for_keg(self)
  end

  sig { returns(T.nilable(T::Array[T.untyped])) }
  def runtime_dependencies
    Keg.cache[:runtime_dependencies] ||= {}
    Keg.cache[:runtime_dependencies][path] ||= tab.runtime_dependencies
  end

  sig { returns(T::Array[String]) }
  def aliases
    # Sandboxed builds can write the tab, so ignore aliases that would escape `opt`.
    (tab.aliases || []).reject { |a| a.include?("/") || Utils::INVALID_PATH_COMPONENTS.include?(a) }
  end

  sig { params(verbose: T::Boolean, dry_run: T::Boolean, overwrite: T::Boolean).void }
  def optlink(verbose: false, dry_run: false, overwrite: false)
    remove_old_aliases
    opt_record.delete if opt_record.symlink? || opt_record.exist?
    make_relative_symlink(opt_record, path, verbose:, dry_run:, overwrite:)
    aliases.each do |a|
      alias_opt_record = opt_record.parent/a
      alias_opt_record.delete if alias_opt_record.symlink? || alias_opt_record.exist?
      make_relative_symlink(alias_opt_record, path, verbose:, dry_run:, overwrite:)
    end

    oldname_opt_records.each do |record|
      record.delete
      make_relative_symlink(record, path, verbose:, dry_run:, overwrite:)
    end
  end

  sig { void }
  def delete_pyc_files!
    path.find { |pn| pn.delete if PYC_EXTENSIONS.include?(pn.extname) }
    path.find { |pn| FileUtils.rm_rf pn if pn.basename.to_s == "__pycache__" }
  end

  sig { void }
  def delete_node_gyp_debris!
    # node-gyp compiles native addons inside the keg at install time and
    # leaves its intermediate objects and static archives behind; they embed
    # build paths that pin bottles and are never needed at run time (addons
    # load the linked `.node` files, not the objects they were linked from).
    # It always writes them into the package's `build` directory, so anything
    # matching elsewhere under `node_modules` is shipped by the package.
    path.find do |pn|
      next unless pn.to_s.include?("/node_modules/")
      next unless pn.to_s.include?("/build/")

      if pn.directory? && pn.basename.to_s == "obj.target"
        FileUtils.rm_rf pn
        Find.prune
      elsif %w[.o .d .a].include?(pn.extname) && pn.file?
        pn.delete
      end
    end
  end

  sig { void }
  def strip_node_gyp_addons!
    strip = which("strip")
    return if strip.nil?

    stripped_files = []
    path.find do |pn|
      next if pn.symlink? || pn.extname != ".node" || pn.to_s.exclude?("/node_modules/")

      # node-gyp addons' `N_OSO`/`N_SO` stab strings embed keg build paths,
      # which pin bottles; stripping debug entries removes them.
      # Strip to a temporary file so a failure (e.g. an addon `strip` cannot
      # parse) leaves the addon untouched.
      stripped = Pathname("#{pn}.stripped")
      if SystemCommand.quiet_system(strip.to_s, "-S", "-o", stripped.to_s, pn.to_s)
        mode = pn.stat.mode
        FileUtils.mv stripped, pn
        pn.chmod mode
        stripped_files << pn
      else
        FileUtils.rm_f stripped
      end
    end

    # `strip -o` writes a new file instead of editing in place, so it never re-signs: reapply the ad-hoc signature.
    codesign_patched_binaries(stripped_files)
  end

  sig { void }
  def normalize_pod2man_outputs!
    # Only process uncompressed manpages, which end in a digit
    manpages = Dir[path/"share/man/*/*.[1-9]{,p,pm}"]
    generated_regex = /^\.\\"\s*Automatically generated by .*\n/
    manpages.each do |f|
      manpage = Pathname.new(f)
      next unless manpage.file?

      content = manpage.read
      unless content.valid_encoding?
        # Occasionally, a manpage might not be encoded as UTF-8. ISO-8859-1 is a
        # common alternative that's worth trying in this case.
        content = File.read(manpage, encoding: "ISO-8859-1")

        # If the encoding is still invalid, we can't do anything about it.
        next unless content.valid_encoding?
      end

      content = content.gsub(generated_regex, "")
      content = content.lines.map do |line|
        if line.start_with?(".TH")
          # Split the line by spaces, but preserve quoted strings
          parts = line.split(/\s(?=(?:[^"]|"[^"]*")*$)/)
          next line if parts.length != 6

          # pod2man embeds the perl version used into the 5th field of the footer
          parts[4]&.gsub!(/^"perl v.*"$/, "\"\"")
          # man extension remove in man files
          parts[2]&.gsub!(/([1-9])(?:pm|p)?/, "\\1")

          "#{parts.join(" ")}\n"
        elsif line.start_with?(".IX")
          # Split the line by spaces, but preserve quoted strings
          parts = line.split(/\s(?=(?:[^"]|"[^"]*")*$)/)
          next line if parts.length != 3
          next line if parts[1] != "Title"

          # man extension remove in man files
          parts[2]&.gsub!(/([1-9])(?:pm|p)?/, "\\1")

          "#{parts.join(" ")}\n"
        else
          line
        end
      end.join

      manpage.atomic_write(content)
    end
  end

  sig { returns(T::Array[String]) }
  def keepme_refs
    keepme = path/KEEPME_FILE
    return [] if !keepme.exist? || !keepme.readable?

    keepme.each_line.select { |ref| File.exist?(ref.strip) }
  end

  sig { returns(T::Array[Pathname]) }
  def binary_executable_or_library_files
    []
  end

  sig { params(file: String).void }
  def codesign_patched_binary(file); end

  sig { params(files: T::Array[Pathname]).void }
  def codesign_patched_binaries(files); end

  private

  sig {
    params(
      dst:       Pathname,
      dry_run:   T::Boolean,
      verbose:   T::Boolean,
      overwrite: T::Boolean,
    ).returns(T.nilable(TrueClass))
  }
  def resolve_any_conflicts(dst, dry_run: false, verbose: false, overwrite: false)
    return unless dst.symlink?

    src = resolved_path(dst)

    # `src` itself may be a symlink, so check lstat to ensure we are dealing with
    # a directory and not a symlink pointing to a directory (which needs to be
    # treated as a file). In other words, we only want to resolve one symlink.

    begin
      stat = src.lstat
    rescue Errno::ENOENT
      # dst is a broken symlink, so remove it.
      dst.unlink unless dry_run
      return
    end

    return unless stat.directory?

    begin
      keg = Keg.for(src)
    rescue NotAKegError
      puts "Won't resolve conflicts for symlink #{dst} as it doesn't resolve into the Cellar." if verbose
      return
    end

    # A dry run leaves the other keg's directory symlink in place, so relinking
    # that keg here would write through the symlink into its own files.
    return true if dry_run

    dst.unlink
    keg.link_dir(src, dry_run: false, verbose: false, overwrite: false) { :mkpath }
    true
  end

  sig { params(dst: Pathname, src: Pathname, verbose: T::Boolean, dry_run: T::Boolean, overwrite: T::Boolean).void }
  def make_relative_symlink(dst, src, verbose: false, dry_run: false, overwrite: false)
    if dst.symlink? && src == resolved_path(dst)
      puts "Skipping; link already exists: #{dst}" if verbose
      return
    end

    # cf. git-clean -n: list files to delete, don't really link or delete
    if dry_run && overwrite
      if dst.symlink?
        puts "#{dst} -> #{resolved_path(dst)}"
      elsif dst.exist?
        puts dst
      end
      return
    end

    # list all link targets
    if dry_run
      puts dst
      return
    end

    if overwrite && (dst.exist? || dst.symlink?)
      record_cask_symlink(dst)
      dst.delete
    end
    dst.make_relative_symlink(src)
  rescue Errno::EEXIST => e
    raise ConflictError.new(self, src.relative_path_from(path), dst, e) if dst.exist? && record_cask_symlink(dst).nil?

    if dst.symlink?
      dst.unlink
      retry
    end
  rescue Errno::EACCES => e
    raise DirectoryNotWritableError.new(self, src.relative_path_from(path), dst, e)
  rescue SystemCallError => e
    raise LinkError.new(self, src.relative_path_from(path), dst, e)
  end

  sig { params(alias_symlink: Pathname, alias_match_path: Pathname, match_parent: T::Boolean).void }
  def remove_alias_symlink(alias_symlink, alias_match_path, match_parent: false)
    if alias_symlink.symlink? && alias_symlink.exist?
      alias_path = alias_symlink.realpath
      alias_path = alias_path.parent if match_parent
      alias_symlink.delete if alias_match_path.exist? && alias_path == alias_match_path.realpath
    elsif alias_symlink.symlink? || alias_symlink.exist?
      alias_symlink.delete
    end
  end

  # Casks skip linking over formula symlinks (`Cask::Artifact::Symlinked#conflicting_formula`) and
  # formulae overwrite cask symlinks, so record `dst` for the trailing warning and rollback if it is one,
  # returning the cask's token.
  sig { params(dst: Pathname).returns(T.nilable(String)) }
  def record_cask_symlink(dst)
    return unless dst.symlink?

    @cask_symlink_tokens ||= begin
      require "cask/caskroom"
      Cask::Caskroom.casks.each_with_object({}) do |cask, tokens|
        cask.artifacts.each do |artifact|
          next unless artifact.is_a?(Cask::Artifact::Symlinked)

          tokens[artifact.target] = cask.token if artifact.target_links_to_source?
        end
      end
    end
    cask_token = @cask_symlink_tokens[dst]
    @overwritten_cask_symlinks[dst] = [cask_token, dst.readlink] if cask_token
    cask_token
  end

  protected

  # symlinks the contents of path+relative_dir recursively into #{HOMEBREW_PREFIX}/relative_dir
  sig {
    params(
      relative_dir: T.any(String, Pathname),
      verbose:      T::Boolean,
      dry_run:      T::Boolean,
      overwrite:    T::Boolean,
      _block:       T.proc.params(relative_path: Pathname).returns(T.nilable(Symbol)),
    ).void
  }
  def link_dir(relative_dir, verbose: false, dry_run: false, overwrite: false, &_block)
    root = path/relative_dir
    return unless root.exist?

    root.find do |src|
      next if src == root

      relative_src = relative_path_from(src, path)
      dst = HOMEBREW_PREFIX + relative_src
      dst.extend ObserverPathnameExtension

      if src.symlink? || src.file?
        Find.prune if File.basename(src) == ".DS_Store"
        resolved_src = resolved_path(src)
        Find.prune if resolved_src == dst
        # Skip symlinks where the source is located in another keg at the same
        # relative path. Split formulae (e.g. llvm + flang) can use these when
        # their binaries need to find files at a specific relative path.
        Find.prune if resolved_src.fnmatch?("#{HOMEBREW_PREFIX}/opt/*/#{relative_src}", File::FNM_PATHNAME)
        # Don't link pyc or pyo files because Python overwrites these
        # cached object files and next time brew wants to link, the
        # file is in the way.
        Find.prune if PYC_EXTENSIONS.include?(src.extname) && src.to_s.include?("/site-packages/")

        case yield relative_path_from(src, root)
        when :skip_file, nil
          Find.prune
        when :info
          next if File.basename(src) == "dir" # skip historical local 'dir' files

          make_relative_symlink(dst, src, verbose:, dry_run:, overwrite:)
          Utils::Path.install_info(dst, verbose: ObserverPathnameExtension.verbose?) unless dry_run
        else
          make_relative_symlink dst, src, verbose:, dry_run:, overwrite:
        end
      elsif src.directory?
        # if the dst dir already exists, keep walking the rest of the tree
        next if dst.directory? && !dst.symlink?

        # no need to put .app bundles in the path, the user can just use
        # spotlight, or the open command and actual mac apps use an equivalent
        Find.prune if src.extname == ".app"

        case yield relative_path_from(src, root)
        when :skip_dir
          Find.prune
        when :mkpath
          next if resolve_any_conflicts(dst, verbose:, dry_run:, overwrite:)

          dst.mkpath unless dry_run
        else
          unless resolve_any_conflicts(dst, verbose:, dry_run:, overwrite:)
            make_relative_symlink(dst, src, verbose:, dry_run:, overwrite:)
            Find.prune
          end
        end
      end
    end
  end
end

require "extend/os/keg"
