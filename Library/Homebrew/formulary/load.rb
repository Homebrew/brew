# typed: strict
# frozen_string_literal: true

module Formulary
  sig {
    params(
      name:          String,
      path:          Pathname,
      contents:      String,
      namespace:     String,
      flags:         T::Array[String],
      ignore_errors: T::Boolean,
      from_metadata: T::Boolean,
    ).returns(T.class_of(Formula))
  }
  def self.load_formula(name, path, contents, namespace, flags:, ignore_errors:, from_metadata: false)
    json = %w[.json .jsonc].include?(path.extname)
    unless json
      if Context.current.metadata_only?
        require "formulary/from_prism_loader"

        return FromPrismLoader.new(name, path, contents, from_metadata:).klass(flags:, ignore_errors:)
      end
      raise "Formula loading disabled by `$HOMEBREW_DISABLE_LOAD_FORMULA`!" if Homebrew::EnvConfig.disable_load_formula?
    end

    Homebrew::Trust.require_trusted_formula!(name, path)

    require "formula"
    require "stringio"

    # Capture stdout to prevent formulae from printing to stdout unexpectedly.
    old_stdout = $stdout
    $stdout = StringIO.new

    namespace = namespace.to_sym
    mod = replace_namespace(namespace)

    eval_formula = lambda do
      # Set `BUILD_FLAGS` in the formula's namespace so we can
      # access them from within the formula's class scope.
      mod.const_set(:BUILD_FLAGS, flags)
      mod.const_set(:LOADED_FROM_METADATA, true) if from_metadata
      if json
        mod.const_set(class_s(name), load_json_formula(contents, path:, from_metadata:, flags:))
      else
        mod.module_eval(contents, path.to_s)
      end
    rescue NameError, ArgumentError, ScriptError, MethodDeprecatedError, MacOSVersion::Error => e
      remove_namespace(namespace)
      raise FormulaUnreadableError.new(name, e)
    end
    ENV.clear_sensitive_environment_for_eval! do
      if ignore_errors && !json
        require "ignorable"

        on_ignorable = lambda do |e|
          case e
          when NameError, ArgumentError, MethodDeprecatedError, MacOSVersion::Error then :ignore
          else :raise
          end
        end
        Ignorable.hook_raise(on_ignorable:, &eval_formula)
      else
        eval_formula.call
      end
    end

    class_name = class_s(name)

    # The formula's class name and module constants are only known at runtime.
    # rubocop:disable Sorbet/ConstantsFromStrings
    begin
      mod.const_get(class_name)
    rescue NameError => e
      class_list = mod.constants
                      .map { |const_name| mod.const_get(const_name) }
                      .grep(Class)
      new_exception = FormulaClassUnavailableError.new(name, path, class_name, class_list)
      remove_namespace(namespace)
      raise new_exception, "", e.backtrace
    end
    # rubocop:enable Sorbet/ConstantsFromStrings
  ensure
    if old_stdout
      warn_about_formula_output(name, path)
      $stdout = old_stdout
    end
  end

  sig { params(name: String, path: Pathname).void }
  private_class_method def self.warn_about_formula_output(name, path)
    return unless $stdout.respond_to?(:string)
    return unless (printed_to_stdout = $stdout.string.strip.presence)

    warning = <<~WARNING
      Formula #{name} attempted to print the following while being loaded:
      #{printed_to_stdout}
    WARNING
    if (message = Utils::Output.issue_reporting_message(Tap.from_path(path)))
      warning += message
    end
    opoo warning
  end

  sig { params(contents: String, path: Pathname, from_metadata: T::Boolean, flags: T::Array[String]).returns(T.class_of(Formula)) }
  private_class_method def self.load_json_formula(contents, path:, from_metadata:, flags:)
    require "package_json"

    if path.extname == ".json"
      raise ArgumentError, "Expected an installed formula snapshot" unless from_metadata

      require "formulary/installed_json"

      InstalledJSON.load(Homebrew::PackageJSON.decode(contents, jsonc: false), path:, flags:)
    else
      tap = Tap.from_path(path) || Homebrew::API.tap_from_source_download(path)
      if !tap&.core_tap? && !(from_metadata && tap.nil?)
        raise ArgumentError, "JSONC formulae are only supported in homebrew/core."
      end

      require "formulary/tap_json"

      TapJSON.load(Homebrew::PackageJSON.decode(contents, jsonc: true), path:)
    end
  rescue JSON::ParserError => e
    raise ArgumentError, e.message
  end

  sig { params(namespace: Symbol).void }
  def self.remove_namespace(namespace)
    remove_const(namespace) if const_defined?(namespace, false)
  end

  # Replace a formula's namespace so reloading does not retain constants from an older definition.
  sig { params(namespace: Symbol).returns(T::Module[T.anything]) }
  def self.replace_namespace(namespace)
    remove_namespace(namespace)
    const_set(namespace, Module.new)
  end

  sig { params(identifier: String).returns(String) }
  def self.namespace_key(identifier)
    Digest::SHA2.hexdigest(
      "#{Homebrew::SimulateSystem.current_os}_#{Homebrew::SimulateSystem.current_arch}:#{identifier}",
    )
  end

  sig { params(string: String).returns(String) }
  def self.replace_placeholders(string)
    string.gsub(HOMEBREW_PREFIX_PLACEHOLDER, HOMEBREW_PREFIX.to_s)
          .gsub(HOMEBREW_CELLAR_PLACEHOLDER, HOMEBREW_CELLAR.to_s)
          .gsub(HOMEBREW_HOME_PLACEHOLDER, Dir.home)
  end

  # Share source across platform-specific classes, rereading it after edits.
  sig { params(path: Pathname).returns(String) }
  def self.formula_contents(path)
    cache["formula_contents"] ||= {}
    stat = path.stat
    cache["formula_contents"][[path.to_s, stat.mtime, stat.ctime, stat.size]] ||=
      path.open("rb") { |file| file.read.force_encoding(Encoding::UTF_8) }.freeze
  end

  sig {
    params(name: String, path: Pathname, flags: T::Array[String], ignore_errors: T::Boolean,
           from_metadata: T::Boolean)
      .returns(T.class_of(Formula))
  }
  def self.load_formula_from_path(name, path, flags:, ignore_errors:, from_metadata: false)
    klass = load_formula(name, path, formula_contents(path), "FormulaNamespace#{namespace_key(path.to_s)}",
                         flags:, ignore_errors:, from_metadata:)
    platform_cache[:path] ||= {}
    platform_cache.fetch(:path)[path.to_s] = klass
  end

  sig { params(name: String).returns(String) }
  def self.class_s(name)
    class_name = name.capitalize
    class_name.gsub!(/[-_.\s][a-zA-Z0-9]/) { |matched| matched.chars.fetch(-1).upcase }
    class_name.tr!("+", "x")
    class_name.sub!(/(.)@(\d)/, "\\1AT\\2")
    class_name
  end
end
