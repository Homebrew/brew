# typed: strict
# frozen_string_literal: true

class Tab
  # Get the {Tab} for the given {Keg},
  # or a fake one if the formula is not installed.
  #
  # @api internal
  sig { params(keg: T.any(Keg, Pathname)).returns(T.attached_class) }
  def self.for_keg(keg)
    path = keg/FILENAME

    tab = if path.exist?
      from_file(path)
    else
      empty
    end

    tab.tabfile = path
    tab
  end

  # Returns a {Tab} for the named formula's installation,
  # or a fake one if the formula is not installed.
  sig { params(name: String).returns(T.attached_class) }
  def self.for_name(name)
    rack = HOMEBREW_CELLAR/name
    if (keg = Keg.from_rack(rack))
      for_keg(keg)
    else
      for_formula(Formulary.from_rack(rack, keg:))
    end
  end

  sig { params(deprecated_options: T::Array[DeprecatedOption], options: Options).returns(Options) }
  def self.remap_deprecated_options(deprecated_options, options)
    deprecated_options.each do |deprecated_option|
      option = options.find { |o| o.name == deprecated_option.old }
      next unless option

      options -= [option]
      options << Option.new(deprecated_option.current, option.description)
    end
    options
  end

  # Returns a {Tab} for an already installed formula,
  # or a fake one if the formula is not installed.
  sig { params(formula: Formula).returns(T.attached_class) }
  def self.for_formula(formula)
    # Later candidates are slower to compute and rarely needed.
    paths = Enumerator.new do |yielder|
      if formula.opt_prefix.symlink? && formula.opt_prefix.directory?
        yielder << Utils::Path.resolved_path(formula.opt_prefix)
      end

      if formula.linked_keg.symlink? && formula.linked_keg.directory?
        yielder << Utils::Path.resolved_path(formula.linked_keg)
      end

      if (dirs = formula.installed_prefixes).length == 1
        yielder << dirs.first
      end

      yielder << formula.latest_installed_prefix
    end

    path = paths.lazy.map { |pathname| pathname/FILENAME }.find(&:file?)

    if path
      tab = from_file(path)
      used_options = remap_deprecated_options(formula.deprecated_options, tab.used_options)
      tab.used_options = used_options.as_flags
    else
      # Without a receipt the installation's tap is unknown.
      tab = empty
      tab.unused_options = formula.options.as_flags
      tab.source["path"] = formula.specified_path.to_s
      tab.source["spec"] = formula.active_spec_sym.to_s
      tab.source["versions"] = {
        "stable"         => formula.stable&.version&.to_s,
        "head"           => formula.head&.version&.to_s,
        "version_scheme" => formula.version_scheme,
      }
    end

    tab
  end

  private

  sig { params(files: T.nilable(T::Array[T.any(Pathname, String)])).returns(T.nilable(T::Array[Pathname])) }
  def file_paths(files)
    files&.map { |file| Pathname(file) }
  end
end
