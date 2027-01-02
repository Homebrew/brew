# typed: strict
# frozen_string_literal: true

require "digest/sha2"
require "cacheable"
require "tab"
require "utils"
require "utils/bottles"
require "utils/output"
require "utils/path"
require "service"
require "trust"
require "extend/hash/deep_transform_values"
require "extend/hash/keys"
require "extend/ENV/sensitive"
require "tap"

require "formulary/from_api"
require "formulary/cache"
require "formulary/keg"
require "formulary/load"
require "formulary/paths"
require "formulary/resolve"
require "formulary/tap"

# The {Formulary} is responsible for creating instances of {Formula}.
# It is not meant to be used directly from formulae.
module Formulary
  extend FromAPI
  extend Context
  extend T::Generic
  extend Cacheable
  extend Utils::Output::Mixin
  include Utils::Output::Mixin

  Cache = type_template { { fixed: T::Hash[String, T.untyped] } }

  # A {FormulaLoader} returns instances of formulae.
  # Subclasses implement loaders for particular sources of formulae.
  class FormulaLoader
    include Context
    include Utils::Output::Mixin

    # The formula's name.
    sig { returns(String) }
    attr_reader :name

    # The formula file's path.
    sig { returns(Pathname) }
    attr_reader :path

    # The name used to install the formula.
    sig { returns(T.nilable(T.any(Pathname, String))) }
    attr_reader :alias_path

    # The formula's tap (`nil` if it should be implicitly determined).
    sig { returns(T.nilable(Tap)) }
    attr_reader :tap

    sig {
      params(name: String, path: Pathname, alias_path: T.nilable(T.any(Pathname, String)), tap: T.nilable(Tap)).void
    }
    def initialize(name, path, alias_path: nil, tap: nil)
      @name = name
      @path = path
      @alias_path = alias_path
      @tap = tap
    end

    # Gets the formula instance.
    # `alias_path` can be overridden here in case an alias was used to refer to
    # a formula that was loaded in another way.
    sig {
      overridable.params(
        spec:          Symbol,
        alias_path:    T.nilable(T.any(Pathname, String)),
        force_bottle:  T::Boolean,
        flags:         T::Array[String],
        ignore_errors: T::Boolean,
      ).returns(Formula)
    }
    def get_formula(spec, alias_path: nil, force_bottle: false, flags: [], ignore_errors: false)
      alias_path ||= self.alias_path
      alias_path = Pathname(alias_path) if alias_path.is_a?(String)
      klass(flags:, ignore_errors:)
        .new(name, path, spec, alias_path:, tap:, force_bottle:)
    rescue FormulaUnavailableError, Homebrew::UntrustedTapError, SignalException, NoMemoryError
      raise
    # A formula can raise its own exception class or call exit while being loaded.
    rescue Exception => e # rubocop:disable Lint/RescueException
      raise unless Context.current.tolerate_formula_load_errors?

      raise FormulaUnreadableError.new(name, e)
    end

    sig { overridable.params(flags: T::Array[String], ignore_errors: T::Boolean).returns(T.class_of(Formula)) }
    def klass(flags:, ignore_errors:)
      load_file(flags:, ignore_errors:) unless Formulary.formula_class_defined_from_path?(path)
      Formulary.formula_class_get_from_path(path)
    end

    private

    sig { overridable.params(flags: T::Array[String], ignore_errors: T::Boolean).void }
    def load_file(flags:, ignore_errors:)
      raise FormulaUnavailableError, name unless path.file?

      Formulary.load_formula_from_path(name, path, flags:, ignore_errors:, from_metadata: is_a?(FromKegLoader))
    end
  end

  # Loads a formula from a bottle.
  class FromBottleLoader < FormulaLoader
    include Utils::Output::Mixin

    sig {
      params(ref: T.any(String, Pathname))
        .returns(T.nilable(T.attached_class))
    }
    def self.try_new(ref)
      from_path(ref)
    end

    # @api private
    sig { params(path: T.any(String, Pathname)).returns(T.nilable(T.attached_class)) }
    def self.from_path(path)
      ref = path.to_s
      new(ref) if HOMEBREW_BOTTLES_EXTNAME_REGEX.match?(ref) && File.exist?(ref)
    end

    sig { params(bottle_name: String).void }
    def initialize(bottle_name)
      bottle_path = Pathname(bottle_name).realpath
      @bottle_path = T.let(bottle_path, Pathname)
      name, full_name = Utils::Bottles.resolve_formula_names(@bottle_path)
      tap, = Tap.with_formula_name(full_name)

      # Mimic a Cellar path to simulate relaxed deprecation behaviour shared with postinstalls.
      cellar_formula_path = HOMEBREW_CELLAR/Utils::Bottles.formula_path(@bottle_path, name:)
      @cellar_formula_path = T.let(cellar_formula_path, Pathname)

      super name, Formulary.path(full_name), tap:
    end

    sig { returns(T.nilable(String)) }
    def ruby_source
      Utils::Bottles.formula_contents(@bottle_path, name:) if @cellar_formula_path.extname == ".rb"
    end

    sig {
      override.params(
        spec:          Symbol,
        alias_path:    T.nilable(T.any(Pathname, String)),
        force_bottle:  T::Boolean,
        flags:         T::Array[String],
        ignore_errors: T::Boolean,
      ).returns(Formula)
    }
    def get_formula(spec, alias_path: nil, force_bottle: false, flags: [], ignore_errors: false)
      formula = begin
        contents = Utils::Bottles.formula_contents(@bottle_path, name:)
        Formulary.from_contents(name, @cellar_formula_path, contents, spec,
                                tap:, force_bottle:, flags:, ignore_errors:, from_metadata: true)
      rescue FormulaUnreadableError => e
        raise if @cellar_formula_path.extname != ".rb" || Context.current.metadata_only?

        opoo <<~EOS
          Unreadable formula in #{@bottle_path}:
          #{e}
        EOS
        nil
      rescue BottleFormulaUnavailableError => e
        raise if @cellar_formula_path.extname != ".rb"

        opoo <<~EOS
          #{e}
          Falling back to non-bottle formula.
        EOS
        nil
      end
      unless formula
        # Use the bottle's path so Formula does not infer a tap from the fallback definition.
        alias_path = Pathname(alias_path) if alias_path.is_a?(String)
        formula = klass(flags:, ignore_errors:).new(
          name, @cellar_formula_path, spec, alias_path:, tap:, force_bottle:
        )
      end
      formula.local_bottle_path = @bottle_path
      formula
    end
  end

  # Loads formulae from disk using a path.
  class FromPathLoader < FormulaLoader
    sig { params(_ref: String, from: T.nilable(Symbol), warn: T::Boolean).returns(NilClass) }
    def self.try_new(_ref, from: nil, warn: false)
      Formulary.odeprecated "Formulary::FromPathLoader.try_new", "Formulary.from_path"
      nil
    end

    sig {
      params(path: T.any(String, Pathname)).returns(T.nilable(T.any(T.attached_class, FromKegLoader)))
    }
    def self.from_path(path)
      path = Pathname(path)
      return unless path.expand_path.exist?

      if (tap = Tap.from_path(path))
        # Only treat symlinks in taps as aliases.
        if path.symlink? && %w[.json .jsonc].exclude?(path.extname)
          alias_path = path
          path = Utils::Path.resolved_path(alias_path)
        end
      else
        # Don't treat cache symlinks as aliases.
        tap = Homebrew::API.tap_from_source_download(path)
      end

      return unless %w[.rb .json .jsonc].include?(path.extname)

      if path.parent.basename.to_s == ".brew"
        begin
          keg = Keg.for(path)
        rescue NotAKegError
          keg = nil
        end
        if keg && path.realpath == Formulary.keg_formula_path(keg, keg.name)
          return FromKegLoader.new(keg.name, path, tap: keg.tab.tap)
        end
      end

      new(path, alias_path:, tap:)
    end

    sig { params(path: T.any(Pathname, String), alias_path: T.nilable(Pathname), tap: T.nilable(Tap)).void }
    def initialize(path, alias_path: nil, tap: nil)
      path = Pathname(path).expand_path
      name = path.basename(path.extname).to_s
      alias_path = alias_path&.expand_path
      alias_dir = alias_path&.dirname

      alias_path = nil if alias_dir != tap&.alias_dir

      super(name, path, alias_path:, tap:)
    end
  end

  # Loads tapped formulae.
  class FromTapLoader < FormulaLoader
    sig { returns(Tap) }
    attr_reader :tap

    sig { returns(Pathname) }
    attr_reader :path

    sig {
      params(ref: String, warn: T::Boolean)
        .returns(T.nilable(T.attached_class))
    }
    def self.try_new(ref, warn: false)
      ref = ref.to_s

      return unless (name_tap_type = Formulary.tap_formula_name_type(ref, warn:))

      loader_from_name_tap_type(name_tap_type)
    end

    sig {
      params(name_tap_type: [String, Tap, T.nilable(Symbol), T.nilable(String)])
        .returns(T.nilable(T.attached_class))
    }
    def self.loader_from_name_tap_type(name_tap_type)
      name, tap, type, alias_name = name_tap_type
      path = Formulary.find_formula_in_tap(name, tap)

      if type == :migration && tap.core_tap? && (loader = FromAPILoader.try_new(name))
        T.cast(loader, T.attached_class)
      else
        new(name, path, tap:, alias_name:)
      end
    end

    sig { params(name: String, path: Pathname, tap: Tap, alias_name: T.nilable(String)).void }
    def initialize(name, path, tap:, alias_name: nil)
      alias_path = tap.alias_dir/alias_name if alias_name

      super(name, path, alias_path:, tap:)
      @tap = tap
    end

    sig {
      override.params(
        spec:          Symbol,
        alias_path:    T.nilable(T.any(Pathname, String)),
        force_bottle:  T::Boolean,
        flags:         T::Array[String],
        ignore_errors: T::Boolean,
      ).returns(Formula)
    }
    def get_formula(spec, alias_path: nil, force_bottle: false, flags: [], ignore_errors: false)
      super
    rescue FormulaUnreadableError => e
      raise TapFormulaUnreadableError.new(tap, name, e.formula_error), "", e.backtrace
    rescue FormulaClassUnavailableError => e
      raise TapFormulaClassUnavailableError.new(tap, name, e.path, e.class_name, e.class_list), "", e.backtrace
    rescue FormulaUnavailableError => e
      raise TapFormulaUnavailableError.new(tap, name), "", e.backtrace
    end

    sig { override.params(flags: T::Array[String], ignore_errors: T::Boolean).void }
    def load_file(flags:, ignore_errors:)
      super
    rescue MethodDeprecatedError => e
      e.source_tap = tap
      raise
    end
  end

  # Loads a formula from a name, as long as it exists only in a single tap.
  class FromNameLoader < FromTapLoader
    extend ::Utils::Output::Mixin

    sig {
      override.params(ref: String, warn: T::Boolean)
              .returns(T.nilable(T.attached_class))
    }
    def self.try_new(ref, warn: false)
      return unless ref.is_a?(String)
      return unless ref.match?(/\A#{HOMEBREW_TAP_FORMULA_NAME_REGEX}\Z/o)

      name = ref.downcase

      # If it exists in the default tap, never treat it as ambiguous with another tap.
      if (core_tap = CoreTap.instance).installed? && (name_tap_type = Formulary.tap_formula_name_type(
        "#{core_tap}/#{name}", warn: false
      ))
        migrated_name, migrated_tap, type = name_tap_type

        warn_about_migration(name, migrated_name, migrated_tap, type, warn:)

        if (core_loader = loader_from_name_tap_type(name_tap_type))&.path&.exist?
          return core_loader
        end
      end

      loaders = Tap.installed
                   .reject(&:core_tap?)
                   .filter_map { |tap| super("#{tap}/#{name}", warn:) }
                   .uniq(&:path)
                   .select { |loader| loader.is_a?(FromAPILoader) || loader.path.exist? }

      case loaders.count
      when 1
        loaders.first
      when 2..Float::INFINITY
        raise TapFormulaAmbiguityError.new(name, loaders)
      end
    end

    sig {
      params(name: String, migrated_name: String, migrated_tap: Tap, type: T.nilable(Symbol), warn: T::Boolean)
        .void
    }
    private_class_method def self.warn_about_migration(name, migrated_name, migrated_tap, type, warn:)
      if warn && [:rename, :migration].include?(type) &&
         !(type == :migration && migrated_tap.core_cask_tap?)
        new_full_name = migrated_tap.core_tap? ? migrated_name : "#{migrated_tap}/#{migrated_name}"
        opoo "Formula #{name} was renamed to #{new_full_name}."
      end
    end
  end

  # Loads a formula from a formula file in a keg.
  class FromKegLoader < FormulaLoader
    sig { params(_ref: String, from: T.nilable(Symbol), warn: T::Boolean).returns(NilClass) }
    def self.try_new(_ref, from: nil, warn: false)
      Formulary.odeprecated "Formulary::FromKegLoader.try_new", "Formulary.from_keg"
      nil
    end
  end

  # Pseudo-loader which will raise a {FormulaUnavailableError} when trying to load the corresponding formula.
  class NullLoader < FormulaLoader
    sig { params(_ref: String, from: T.nilable(Symbol), warn: T::Boolean).returns(NilClass) }
    def self.try_new(_ref, from: nil, warn: false)
      Formulary.odeprecated "Formulary::NullLoader.try_new", "Formulary::NullLoader.new"
      nil
    end

    sig { params(ref: T.any(String, Pathname)).void }
    def initialize(ref)
      name = File.basename(ref, ".rb")
      super name, Formulary.core_path(name)
    end

    sig {
      override.params(
        _spec:         Symbol,
        alias_path:    T.nilable(T.any(Pathname, String)),
        force_bottle:  T::Boolean,
        flags:         T::Array[String],
        ignore_errors: T::Boolean,
      ).returns(Formula)
    }
    def get_formula(_spec, alias_path: nil, force_bottle: false, flags: [], ignore_errors: false)
      raise FormulaUnavailableError, name
    end
  end

  # Deprecated entry points. They never discover or evaluate source files.
  class FromURILoader
    sig { params(_ref: String, from: T.nilable(Symbol), warn: T::Boolean).returns(NilClass) }
    def self.try_new(_ref, from: nil, warn: false)
      Formulary.odeprecated "Formulary::FromURILoader.try_new", "Formulary.from_path for internal source loading"
      nil
    end

    sig { params(url: String, from: T.nilable(Symbol)).void }
    def initialize(url, from: nil)
      Formulary.odeprecated "Formulary::FromURILoader.new", "Formulary.from_path for internal source loading"
      raise FormulaUnavailableError, url
    end
  end

  class FromCacheLoader
    sig { params(_ref: String, from: T.nilable(Symbol), warn: T::Boolean).returns(NilClass) }
    def self.try_new(_ref, from: nil, warn: false)
      Formulary.odeprecated "Formulary::FromCacheLoader.try_new", "Formulary.from_path for internal source loading"
      nil
    end

    sig {
      params(name: String, _path: Pathname, alias_path: T.nilable(T.any(String, Pathname)), tap: T.nilable(Tap)).void
    }
    def initialize(name, _path, alias_path: nil, tap: nil)
      Formulary.odeprecated "Formulary::FromCacheLoader.new", "Formulary.from_path for internal source loading"
      raise FormulaUnavailableError, name
    end
  end

  # Load formulae directly from their contents.
  class FormulaContentsLoader < FormulaLoader
    # The formula's contents.
    sig { returns(String) }
    attr_reader :contents

    sig { params(name: String, path: Pathname, contents: String, tap: T.nilable(Tap), from_metadata: T::Boolean).void }
    def initialize(name, path, contents, tap: nil, from_metadata: false)
      @contents = contents
      @from_metadata = from_metadata
      super name, path, tap:
    end

    sig { override.params(flags: T::Array[String], ignore_errors: T::Boolean).returns(T.class_of(Formula)) }
    def klass(flags:, ignore_errors:)
      namespace = "FormulaNamespace#{Digest::MD5.hexdigest(contents.to_s)}"
      Formulary.load_formula(name, path, contents, namespace, flags:, ignore_errors:, from_metadata: @from_metadata)
    end
  end

  # Load a formula from the API.
  class FromAPILoader < FormulaLoader
    sig {
      params(ref: String, warn: T::Boolean)
        .returns(T.nilable(T.attached_class))
    }
    def self.try_new(ref, warn: false)
      return if Homebrew::EnvConfig.no_install_from_api?
      return unless ref.is_a?(String)
      return unless (name = ref[HOMEBREW_DEFAULT_TAP_FORMULA_REGEX, :name])
      if !Homebrew::API.formula_name?(name) &&
         !Homebrew::API.formula_aliases.key?(name) &&
         !Homebrew::API.formula_renames.key?(name)
        return
      end

      ref = "#{CoreTap.instance}/#{name}"

      return unless (name_tap_type = Formulary.tap_formula_name_type(ref, warn:))

      name, tap, _type, alias_name = name_tap_type

      new(name, tap:, alias_name:)
    end

    sig { params(name: String, tap: T.nilable(Tap), alias_name: T.nilable(String)).void }
    def initialize(name, tap: nil, alias_name: nil)
      alias_path = CoreTap.instance.alias_dir/alias_name if alias_name

      super(name, Formulary.core_path(name), alias_path:, tap:)
    end

    sig { override.params(flags: T::Array[String], ignore_errors: T::Boolean).returns(T.class_of(Formula)) }
    def klass(flags:, ignore_errors:)
      load_from_api(flags:) unless Formulary.formula_class_defined_from_api?(name)
      Formulary.formula_class_get_from_api(name)
    end

    private

    sig { overridable.params(flags: T::Array[String]).void }
    def load_from_api(flags:)
      formula_struct = Homebrew::API::Internal.formula_struct(name)
      api_source = Homebrew::API::Internal.formula_hash(name)
      tap_git_head = Homebrew::API::Internal.formula_tap_git_head

      raise FormulaUnavailableError, name if api_source.nil?

      Formulary.load_formula_from_struct!(name, formula_struct, api_source:, tap_git_head:, flags:,
                                          internal_api: true)
    end
  end

  # Load formulae directly from their JSON contents.
  class FormulaJSONContentsLoader < FromAPILoader
    sig { params(name: String, contents: T::Hash[String, T.untyped], tap: T.nilable(Tap), alias_name: T.nilable(String)).void }
    def initialize(name, contents, tap: nil, alias_name: nil)
      @contents = contents
      super(name, tap: tap, alias_name: alias_name)
    end

    private

    sig { override.params(flags: T::Array[String]).void }
    def load_from_api(flags:)
      tap_git_head = @contents.fetch("tap_git_head", "")
      formula_struct = Homebrew::API::Formula::FormulaStructGenerator.generate_formula_struct_hash(@contents)
      Formulary.load_formula_from_struct!(name, formula_struct, api_source: @contents, tap_git_head:, flags:)
    end
  end

  # Look up a formula by name, without interpreting paths, bottles or source.
  # Its type is a comment so that a name that is not a string is unavailable, not a `TypeError`.
  #: (String, ?Symbol, ?alias_path: (Pathname | String)?, ?warn: bool, ?force_bottle: bool, ?flags: Array[String], ?ignore_errors: bool) -> Formula
  def self.factory(
    ref,
    spec = :stable,
    alias_path: nil,
    warn: false,
    force_bottle: false,
    flags: [],
    ignore_errors: false
  )
    cache_key = "name:#{ref}-#{spec}-#{alias_path}"
    if factory_cached? && factory_cache.key?(cache_key) && Utils::Path.valid_package_name?(ref)
      return factory_cache.fetch(cache_key)
    end

    loader = loader_for(ref, warn:)
    formula = loader.get_formula(spec, alias_path:, force_bottle:, flags:, ignore_errors:)

    factory_cache[cache_key] ||= formula if factory_cached?

    formula
  end

  # Its type is a comment, as for `factory`.
  #: (String, ?warn: bool) -> FormulaLoader
  def self.loader_for(ref, warn: true)
    unless Utils::Path.valid_package_name?(ref)
      opoo "Loading formulae from paths or URLs is not supported; use a formula name." if warn
      return NullLoader.new(ref.to_s)
    end

    loader = FromAPILoader.try_new(ref, warn:) ||
             FromTapLoader.try_new(ref, warn:) ||
             FromNameLoader.try_new(ref, warn:) ||
             NullLoader.new(ref)
    $stderr.puts "#{$PROGRAM_NAME} (#{loader.class}): loading #{ref}" if verbose? && debug?
    loader
  end
end
