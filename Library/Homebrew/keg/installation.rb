# typed: strict
# frozen_string_literal: true

class Keg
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

  sig { returns(Tab) }
  def tab
    Tab.for_keg(self)
  end

  sig { returns(T.nilable(T::Array[T.untyped])) }
  def runtime_dependencies
    Keg.cache[:runtime_dependencies] ||= {}
    Keg.cache[:runtime_dependencies][path] ||= tab.runtime_dependencies
  end
end
