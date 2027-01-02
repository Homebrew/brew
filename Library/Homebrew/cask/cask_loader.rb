# typed: strict
# frozen_string_literal: true

require "cask/cask"
require "utils/output"
require "utils/path"
require "extend/hash/keys"
require "extend/ENV/sensitive"
require "api"
require "trust"

module Cask
  # Loads a cask from various sources.
  module CaskLoader
    extend Context
    extend ::Utils::Output::Mixin

    module ILoader
      extend T::Helpers
      include ::Utils::Output::Mixin

      interface!

      sig { abstract.params(config: T.nilable(Config)).returns(Cask) }
      def load(config:); end
    end

    # Loads a cask from a string.
    class AbstractContentLoader
      include ILoader
      extend T::Helpers

      abstract!

      sig { returns(String) }
      attr_reader :content

      sig { overridable.returns(T.nilable(Tap)) }
      attr_reader :tap

      sig { void }
      def initialize
        @content = T.let("", String)
        @tap = T.let(nil, T.nilable(Tap))
        @config = T.let(nil, T.nilable(Config))
      end

      private

      sig {
        overridable.params(
          header_token: String,
          block:        T.nilable(T.proc.bind(DSL).void),
        ).returns(Cask)
      }
      def cask(header_token, &block)
        Cask.new(header_token, source: content, tap:, config: @config, &block)
      end
    end

    # Read declarations without executing the cask block. Path loaders also check the token and record the path.
    class FromPrismLoader < AbstractContentLoader
      sig { params(content: String, tap: T.nilable(Tap)).void }
      def initialize(content = "", tap: nil)
        super()

        @content = content.dup.force_encoding("UTF-8")
        @tap = tap
      end

      sig { override.params(config: T.nilable(Config)).returns(Cask) }
      def load(config:)
        require "ruby_metadata"

        @config = config
        token, body = Homebrew::RubyMetadata.cask(content)
        cask(token) { Homebrew::RubyMetadata.read(self, body, :cask) }
      end
    end

    # Loads a cask from a string.
    class FromContentLoader < FromPrismLoader
      sig {
        params(_ref: String, warn: T::Boolean).returns(NilClass)
      }
      def self.try_new(_ref, warn: false)
        CaskLoader.odeprecated "Cask::CaskLoader::FromContentLoader.try_new", "Cask::CaskLoader.from_content"
        nil
      end

      sig { override.params(config: T.nilable(Config)).returns(Cask) }
      def load(config:)
        return super if Context.current.metadata_only?

        @config = config
        cask = ENV.clear_sensitive_environment_for_eval! do
          instance_eval(content, "(cask content)")
        end
        raise CaskUnavailableError.new("(content)", "Source does not contain a cask.") unless cask.is_a?(Cask)

        cask
      end
    end

    # Loads a cask from a path.
    class FromPathLoader < FromPrismLoader
      sig {
        overridable.params(_ref: String, warn: T::Boolean).returns(T.nilable(T.any(T.attached_class, FromAPILoader)))
      }
      def self.try_new(_ref, warn: false)
        CaskLoader.odeprecated "Cask::CaskLoader::FromPathLoader.try_new", "Cask::CaskLoader.from_path"
        nil
      end

      sig { params(pathname: Pathname, valid_extnames: T::Array[String]).returns(T::Boolean) }
      def self.invalid_path?(pathname, valid_extnames: %w[.rb .json .jsonc])
        return true if valid_extnames.exclude?(pathname.extname)

        @invalid_basenames ||= T.let(%w[INSTALL_RECEIPT.json sbom.spdx.json].freeze, T.nilable(T::Array[String]))
        @invalid_basenames.include?(pathname.basename.to_s)
      end

      sig { returns(String) }
      attr_reader :token

      sig { returns(Pathname) }
      attr_reader :path

      sig { params(from_installed_caskfile: T::Boolean).void }
      attr_writer :from_installed_caskfile

      sig { params(path: T.any(Pathname, String), token: T.nilable(String)).void }
      def initialize(path, token: nil)
        super()

        path = Pathname(path).expand_path

        @token = T.let(CaskLoader.token_from_path(path), String)
        @path = T.let(path, Pathname)
        @tap = Tap.from_path(path) || Homebrew::API.tap_from_source_download(path)
        @from_installed_caskfile = T.let(false, T::Boolean)
        @api_fallback = T.let(true, T::Boolean)
      end

      sig { override.params(config: T.nilable(Config)).returns(Cask) }
      def load(config:)
        raise CaskUnavailableError.new(token, "'#{path}' does not exist.")  unless path.exist?
        raise CaskUnavailableError.new(token, "'#{path}' is not readable.") unless path.readable?
        raise CaskUnavailableError.new(token, "'#{path}' is not a file.")   unless path.file?

        source_tap = tap if path.extname == ".rb" || !@from_installed_caskfile
        Homebrew::Trust.require_trusted_cask!(token, path, tap: source_tap)

        @content = path.read(encoding: "UTF-8")
        @config = config

        return load_json(content, config:) if %w[.json .jsonc].include?(path.extname)

        begin
          return super if Context.current.metadata_only?

          ENV.clear_sensitive_environment_for_eval! do
            cask = instance_eval(content, path.to_s)
            raise CaskUnreadableError.new(token, "'#{path}' does not contain a cask.") unless cask.is_a?(Cask)

            cask
          end
        rescue NameError, ArgumentError, ScriptError => e
          error = CaskUnreadableError.new(token, e.message)
          error.set_backtrace e.backtrace
          raise error
        rescue CaskInvalidError => e # e.g. NoMethodError from removed DSL methods, wrapped
          # as CaskInvalidError by Cask#refresh before reaching here.
          if @from_installed_caskfile
            error = CaskUnreadableError.new(token, e.reason)
            error.set_backtrace e.backtrace
            raise error
          end
          raise
        end
      end

      sig { params(content: String, config: T.nilable(Config)).returns(Cask) }
      def load_json(content, config:)
        source_tap = tap unless @from_installed_caskfile
        if source_tap && path.extname == ".json"
          raise CaskUnavailableError.new(token, "Tap cask definitions must use .rb or .jsonc.")
        end

        data = if path.extname == ".jsonc"
          unless source_tap&.core_cask_tap?
            raise CaskUnavailableError.new(token, "JSONC casks are only supported in homebrew/cask.")
          end

          require "cask/tap_json"

          raise ArgumentError, "Reserved cask filename" if path.stem != token

          TapJSON.parse(content, path:)
        else
          JSON.parse(content)
        end
        raise CaskUnreadableError.new(token, "Expected a JSON object") unless data.is_a?(Hash)

        FromAPILoader.new(
          token,
          from_json:               data,
          path:,
          source_tap:,
          from_installed_caskfile: @from_installed_caskfile,
          from_internal_json:      source_tap.nil? && path.to_s.end_with?(".internal.json"),
          api_fallback:            @api_fallback,
        ).load(config:)
      rescue CaskInvalidError => e
        raise unless @from_installed_caskfile

        raise CaskUnreadableError.new(token, e.reason), e.message, e.backtrace
      rescue JSON::ParserError, KeyError, ArgumentError, TypeError => e
        raise unless source_tap

        raise CaskUnreadableError.new(token, "#{path}: #{e.message}")
      end

      private

      sig {
        override.params(
          header_token: String,
          block:        T.nilable(T.proc.bind(DSL).void),
        ).returns(Cask)
      }
      def cask(header_token, &block)
        raise CaskTokenMismatchError.new(token, header_token) if token != header_token

        Cask.new(header_token, sourcefile_path: path, source: content, tap:,
                               loaded_from_metadata: @from_installed_caskfile, config: @config, &block)
      end
    end

    # Loads a cask from a specific tap.
    class FromTapLoader < FromPathLoader
      sig { override.returns(Tap) }
      attr_reader :tap

      sig {
        override.params(ref: String, warn: T::Boolean)
                .returns(T.nilable(T.any(T.attached_class, FromAPILoader)))
      }
      def self.try_new(ref, warn: false)
        return unless (token_tap_type = CaskLoader.tap_cask_token_type(ref, warn:))

        loader_from_token_tap_type(token_tap_type)
      end

      sig {
        params(token_tap_type: [String, Tap, T.nilable(Symbol)])
          .returns(T.nilable(T.any(T.attached_class, FromAPILoader)))
      }
      def self.loader_from_token_tap_type(token_tap_type)
        token, tap, type = token_tap_type

        if type == :migration && tap.core_cask_tap? && (loader = FromAPILoader.try_new(token))
          loader
        else
          new("#{tap}/#{token}")
        end
      end

      sig { params(tapped_token: String).void }
      def initialize(tapped_token)
        tap_with_token = Tap.with_cask_token(tapped_token)
        raise "unexpected nil Tap.with_cask_token" unless tap_with_token

        tap, token = tap_with_token
        cask = CaskLoader.find_cask_in_tap(token, tap)
        super cask
        @tap = T.let(tap, Tap)
      end

      sig { override.params(config: T.nilable(Config)).returns(Cask) }
      def load(config:)
        raise TapCaskUnavailableError.new(tap, token) unless tap.installed?

        super
      end
    end

    # Loads a cask from the JSON API.
    class FromAPILoader
      include ILoader

      sig { returns(String) }
      attr_reader :token

      sig { returns(Pathname) }
      attr_reader :path

      sig { returns(T.nilable(T::Hash[String, T.untyped])) }
      attr_reader :from_json

      sig { returns(T::Boolean) }
      attr_reader :api_fallback

      sig {
        params(ref: String, warn: T::Boolean)
          .returns(T.nilable(FromAPILoader))
      }
      def self.try_new(ref, warn: false)
        return unless CoreCaskTap.instance.use_api?
        return unless (token = ref[HOMEBREW_DEFAULT_TAP_CASK_REGEX, :token])
        if !Homebrew::API.cask_token?(token) &&
           !Homebrew::API.cask_renames.key?(token)
          return
        end

        ref = "#{CoreCaskTap.instance}/#{token}"

        return unless (token_tap_type = CaskLoader.tap_cask_token_type(ref, warn:))

        token, tap, = token_tap_type
        new("#{tap}/#{token}")
      end

      sig {
        params(
          token:                   String,
          from_json:               T.nilable(T::Hash[String, T.untyped]),
          path:                    T.nilable(Pathname),
          source_tap:              T.nilable(Tap),
          from_installed_caskfile: T::Boolean,
          from_internal_json:      T::Boolean,
          api_fallback:            T::Boolean,
        ).void
      }
      def initialize(token, from_json: nil, path: nil, source_tap: nil, from_installed_caskfile: false,
                     from_internal_json: false, api_fallback: true)
        @token = T.let(token.sub(%r{^homebrew/(?:homebrew-)?cask/}i, ""), String)
        sourcefile_path = if path
          path
        elsif from_json
          from_internal_json ? Homebrew::API::Internal.cached_packages_json_file_path : Homebrew::API::Cask.cached_json_file_path
        else
          Homebrew::API.cached_cask_json_file_path
        end
        @sourcefile_path = T.let(sourcefile_path, Pathname)
        path ||= CaskLoader.default_path(@token)
        @path = T.let(path, Pathname)
        @source_tap = source_tap
        @from_json = from_json
        @from_installed_caskfile = from_installed_caskfile
        @from_internal_json = from_internal_json
        @api_fallback = api_fallback
      end

      # This is a false positive incompatibililty warning, due to Kernel#load being overridden.
      sig { override(allow_incompatible: true).params(config: T.nilable(Config)).returns(Cask) } # rubocop:disable Sorbet/AllowIncompatibleOverride
      def load(config:)
        api_source = from_json
        if api_source.nil?
          cask_struct = Homebrew::API::Internal.cask_struct(token)
          api_source = Homebrew::API::Internal.cask_hash(token)
          raise KeyError, "key not found: #{token.inspect}" if api_source.nil?

          tap_git_head = Homebrew::API::Internal.cask_tap_git_head

          load_from_struct(config:, cask_struct:, api_source:, tap_git_head:, internal_api: true)
        elsif @from_internal_json
          api_source = api_source.dup
          tap_git_head = api_source.delete("tap_git_head")
          cask_struct = Homebrew::API::CaskStruct.deserialize(api_source)

          load_from_struct(config:, cask_struct:, api_source:, tap_git_head:, internal_api: true)
        else
          if @from_installed_caskfile
            api_source = api_source.dup
            api_source["version"] = api_source["version"].presence
            api_source["version"] ||= @sourcefile_path.dirname.dirname.dirname.basename.to_s.presence
            installed_tab = CaskLoader.load_installed_tab(token)
            api_source["version"] ||= installed_tab.version.presence
            api_source["artifacts"] ||= installed_tab.uninstall_artifacts.presence
            api_source["artifacts"] ||= CaskLoader.resolve_installed_artifacts(
              token, tap: installed_tab.tap, api_fallback: @api_fallback
            )

            restore_formula_dependencies(api_source, installed_tab)
          end

          tap_git_head = api_source["tap_git_head"]
          cask_struct = Homebrew::API::Cask::CaskStructGenerator.generate_cask_struct_hash(
            api_source, ignore_types: @from_installed_caskfile
          )

          load_from_struct(config:, cask_struct:, api_source:, tap_git_head:)
        end
      end

      sig { params(dsl: DSL, data: Homebrew::API::CaskStruct).void }
      def apply_install_stanzas(dsl, data)
        dsl.auto_updates data.auto_updates if data.auto_updates?
        dsl.conflicts_with(**data.conflicts_with_args) if data.conflicts?

        data.renames.each do |from, to|
          dsl.rename from, to
        end

        if data.depends_on?
          data.depends_on_args.each do |key, value|
            dsl.depends_on(key => value)
          rescue CaskInvalidError => e
            raise unless e.cause&.cause.is_a?(MacOSVersion::Error)

            odebug "Ignored invalid macOS version dependency in cask '#{token}': #{value.inspect} (#{e.message})"
          end
        end

        if data.container?
          dsl.container(nested: data.container_args[:nested],
                        type:   data.container_args[:type])
        end

        data.artifacts(appdir: dsl.appdir).each do |key, args, kwargs, block|
          unless DSL::ARTIFACT_DSL_METHODS.include?(key)
            odebug "Ignoring unsupported artifact stanza '#{key}' in cask '#{token}'"
            next
          end

          dsl.public_send(key, *args, **kwargs, &block)
        end

        if (caveats_string = data.caveats(appdir: dsl.appdir).presence)
          dsl.caveats caveats_string
        end

        return unless data.caveats_rosetta

        dsl.caveats do
          T.bind(self, DSL::Caveats)
          requires_rosetta
        end
      end

      private

      sig { params(api_source: T::Hash[String, T.untyped], installed_tab: Tab).void }
      def restore_formula_dependencies(api_source, installed_tab)
        if api_source.dig("depends_on", "formula").blank? &&
           (formula_deps = Hash.try_convert(installed_tab.runtime_dependencies)
                               &.transform_keys(&:to_s)
                               &.fetch("formula", nil)).is_a?(Array)
          api_source["depends_on"] = (api_source["depends_on"] || {}).merge(
            "formula" => formula_deps.filter_map do |dep|
              dep["full_name"] if dep.is_a?(Hash) && dep["declared_directly"]
            end,
          )
        end
      end

      sig {
        params(
          config:       T.nilable(Config),
          cask_struct:  Homebrew::API::CaskStruct,
          api_source:   T::Hash[String, T.untyped],
          tap_git_head: T.nilable(String),
          internal_api: T::Boolean,
        ).returns(Cask)
      }
      def load_from_struct(config:, cask_struct:, api_source:, tap_git_head:, internal_api: false)
        cask_options = {
          loaded_from_api:          @source_tap.nil?,
          loaded_from_internal_api: internal_api,
          loaded_from_metadata:     @from_installed_caskfile,
          api_source:,
          sourcefile_path:          @sourcefile_path,
          source:                   JSON.pretty_generate(api_source),
          config:,
          loader:                   self,
        }

        if @source_tap
          cask_options.delete(:api_source)
          cask_options[:tap] = @source_tap
        elsif @from_installed_caskfile && (installed_tap = CaskLoader.load_installed_tab(token).tap)
          cask_options[:tap] = installed_tap
        elsif (tap_string = cask_struct.tap_string)
          cask_options[:tap] = Tap.fetch(tap_string)
        end

        loader = self
        api_cask = Cask.new(token, **cask_options) do
          data = if cask_struct.language_variations.empty?
            cask_struct
          else
            cask_struct.localise(cask.config.languages)
          end
          version data.version
          sha256 data.sha256

          url(*data.url_args, **data.url_kwargs)
          data.names.each do |cask_name|
            name cask_name
          end
          desc data.desc if data.desc?
          homepage data.homepage if data.homepage?

          deprecate!(**data.deprecate_args) if data.deprecate?
          disable!(**data.disable_args) if data.disable?

          if (reason = data.no_autobump_message)
            set_no_autobump(because: reason, from_metadata: cask.loaded_from_metadata?)
          end

          loader.apply_install_stanzas(self, data)
        end
        api_cask.populate_from_api!(cask_struct, tap_git_head:) unless @source_tap
        api_cask
      end
    end

    # Loader which tries loading casks from tap paths, failing
    # if the same token exists in multiple taps.
    class FromNameLoader < FromTapLoader
      extend ::Utils::Output::Mixin

      sig {
        override.params(ref: String, warn: T::Boolean)
                .returns(T.nilable(T.any(T.attached_class, FromAPILoader)))
      }
      def self.try_new(ref, warn: false)
        return unless ref.match?(/\A#{HOMEBREW_TAP_CASK_TOKEN_REGEX}\Z/o)

        token = ref.downcase

        # If it exists in the default tap, never treat it as ambiguous with another tap.
        if (core_cask_tap = CoreCaskTap.instance).installed? && (token_tap_type = CaskLoader.tap_cask_token_type(
          "#{core_cask_tap}/#{token}", warn: false
        ))
          warn_about_renamed_cask(token, token_tap_type, warn:)

          if (core_cask_loader = loader_from_token_tap_type(token_tap_type))&.path&.exist?
            return core_cask_loader
          end
        end

        loaders = Tap.select { |tap| tap.installed? && !tap.core_cask_tap? }
                     .filter_map { |tap| super("#{tap}/#{token}", warn:) }
                     .uniq(&:path)
                     .select { |loader| loader.is_a?(FromAPILoader) || loader.path.exist? }

        case loaders.count
        when 1
          loaders.first
        when 2..Float::INFINITY
          raise TapCaskAmbiguityError.new(token, loaders)
        end
      end

      sig { params(token: String, token_tap_type: [String, Tap, T.nilable(Symbol)], warn: T::Boolean).void }
      private_class_method def self.warn_about_renamed_cask(token, token_tap_type, warn:)
        migrated_token, migrated_tap, type = token_tap_type

        if warn && [:rename, :migration].include?(type) &&
           !(type == :migration && migrated_tap.core_tap?)
          new_name = migrated_tap.core_cask_tap? ? migrated_token : "#{migrated_tap}/#{migrated_token}"
          opoo "Cask #{token} was renamed to #{new_name}."
        end
      end
    end

    # Loader which loads a cask from the installed cask file.
    class FromInstalledPathLoader < FromPathLoader
      sig {
        override.params(_ref: String, warn: T::Boolean, api_fallback: T::Boolean).returns(NilClass)
      }
      def self.try_new(_ref, warn: false, api_fallback: true)
        CaskLoader.odeprecated "Cask::CaskLoader::FromInstalledPathLoader.try_new", "Cask::CaskLoader.load_from_installed_caskfile"
        nil
      end

      sig { params(path: T.any(Pathname, String), token: String, api_fallback: T::Boolean).void }
      def initialize(path, token: "", api_fallback: true)
        super(path, token:)

        installed_tap = Cask.new(@token).tab.tap
        @tap = installed_tap if installed_tap
        @from_installed_caskfile = T.let(true, T::Boolean)
        @api_fallback = api_fallback
      end
    end

    # Pseudo-loader which raises an error when trying to load the corresponding cask.
    class NullLoader < FromPathLoader
      sig { override.params(_ref: String, warn: T::Boolean).returns(NilClass) }
      def self.try_new(_ref, warn: false)
        CaskLoader.odeprecated "Cask::CaskLoader::NullLoader.try_new", "Cask::CaskLoader::NullLoader.new"
        nil
      end

      sig { params(ref: T.any(String, Pathname)).void }
      def initialize(ref)
        token = File.basename(ref, ".rb")
        super CaskLoader.default_path(token)
      end

      sig { override.params(config: T.nilable(Config)).returns(Cask) }
      def load(config:)
        raise CaskUnavailableError.new(token, "No Cask with this name exists.")
      end
    end

    # Deprecated entry points. They never discover or evaluate source files.
    class FromURILoader
      sig { params(_ref: String, warn: T::Boolean).returns(NilClass) }
      def self.try_new(_ref, warn: false)
        CaskLoader.odeprecated "Cask::CaskLoader::FromURILoader.try_new", "Cask::CaskLoader.from_path"
        nil
      end

      sig { params(url: String).void }
      def initialize(url)
        CaskLoader.odeprecated "Cask::CaskLoader::FromURILoader.new", "Cask::CaskLoader.from_path"
        raise CaskUnavailableError.new(url, "Loading casks from URLs is unsupported.")
      end
    end

    class FromInstanceLoader
      sig { params(_ref: T.any(String, Cask), warn: T::Boolean).returns(NilClass) }
      def self.try_new(_ref, warn: false)
        CaskLoader.odeprecated "Cask::CaskLoader::FromInstanceLoader.try_new", "the existing cask instance"
        nil
      end

      sig { params(cask: Cask).void }
      def initialize(cask)
        CaskLoader.odeprecated "Cask::CaskLoader::FromInstanceLoader.new", "the existing cask instance"
        raise CaskUnavailableError.new(cask.token, "Use the existing cask instance directly.")
      end
    end

    sig {
      params(ref: String, need_path: T::Boolean,
             warn: T::Boolean).returns(T.any(FromAPILoader, FromTapLoader, NullLoader))
    }
    def self.for(ref, need_path: false, warn: true)
      odeprecated "Cask::CaskLoader.for", "Cask::CaskLoader.loader_for"
      loader_for(ref, warn:)
    end

    sig { params(ref: String).returns(Pathname) }
    def self.path(ref)
      loader_for(ref).path
    end

    # Look up a cask by name, without interpreting paths or Ruby source.
    # Its type is a comment so that a name that is not a string is unavailable, not a `TypeError`.
    #: (String, ?config: Config?, ?warn: bool, ?fallback_to_installed: bool) -> Cask
    def self.load(ref, config: nil, warn: true, fallback_to_installed: false)
      loader_for(ref, warn:).load(config:)
    rescue CaskUnreadableError
      raise
    rescue CaskUnavailableError, TapCaskAmbiguityError
      raise if !fallback_to_installed || !ref.is_a?(String)

      load_prefer_installed(ref, config:, warn:)
    end

    # @api private
    # Load a parent-selected source file. Homebrew/brew callers only.
    sig { params(path: T.any(String, Pathname), config: T.nilable(Config)).returns(Cask) }
    def self.from_path(path, config: nil)
      path = Pathname(path)
      raise CaskUnavailableError.new(path.to_s, "Invalid cask source path.") if FromPathLoader.invalid_path?(path)

      FromPathLoader.new(path).load(config:)
    end

    # @api private
    # Read a historical blob using its original format, even after the path was removed.
    sig {
      params(content: String, config: T.nilable(Config), tap: T.nilable(Tap), path: T.nilable(Pathname)).returns(Cask)
    }
    def self.from_content(content, config: nil, tap: nil, path: nil)
      if path && path.extname == ".jsonc"
        return FromPathLoader.new(path).load_json(content, config:)
      end

      FromContentLoader.new(content, tap:).load(config:)
    end

    # Loads a bare cask token without interpreting it as source, a path or a URI.
    sig { params(name: String, warn: T::Boolean).returns(Cask) }
    def self.load_from_name(name, warn: true)
      if !name.match?(/\A#{HOMEBREW_TAP_CASK_TOKEN_REGEX}\z/o) || ::Utils::INVALID_PATH_COMPONENTS.include?(name)
        raise CaskUnavailableError.new(name, "Invalid cask token.")
      end

      load(name, warn:)
    end

    # Select only name-based sources: API, qualified tap then unqualified tap lookup.
    # Its type is a comment, as for `load`.
    #: (String, ?warn: bool) -> (FromAPILoader | FromTapLoader | NullLoader)
    def self.loader_for(ref, warn: true)
      unless ::Utils::Path.valid_package_name?(ref)
        opoo "Loading casks from paths, URLs or Ruby source is not supported; use a cask name." if warn
        return NullLoader.new(ref.to_s)
      end

      loader = FromAPILoader.try_new(ref, warn:) ||
               FromTapLoader.try_new(ref, warn:) ||
               FromNameLoader.try_new(ref, warn:) ||
               NullLoader.new(ref)
      $stderr.puts "#{$PROGRAM_NAME} (#{loader.class}): loading #{ref}" if verbose? && debug?
      loader
    end

    # @api private
    # Resolve a name using its receipt's tap, with an installed-source fallback.
    sig { params(ref: String, config: T.nilable(Config), warn: T::Boolean).returns(Cask) }
    def self.load_prefer_installed(ref, config: nil, warn: true)
      unless ::Utils::Path.valid_package_name?(ref)
        raise CaskUnavailableError.new(ref, "Invalid cask name.")
      end

      tap, token = Tap.with_cask_token(ref)
      token ||= ref
      installed_cask = Cask.new(token)
      installed_tap = begin
        load_installed_tab(installed_cask).tap
      rescue Tap::InvalidNameError
        nil
      end
      tap ||= installed_tap

      begin
        name = tap ? "#{tap}/#{token}" : token
        self.load(name, config:, warn:)
      rescue CaskUnreadableError
        raise
      rescue CaskUnavailableError
        raise if tap && tap != installed_tap

        installed_path = installed_cask.installed_caskfile
        raise unless installed_path

        load_from_installed_caskfile(installed_path, config:, warn:)
      end
    end

    # @api private
    # Load only the recorded installed source file, with optional API artifact recovery.
    sig {
      params(path: Pathname, config: T.nilable(Config), warn: T::Boolean, api_fallback: T::Boolean)
        .returns(Cask)
    }
    def self.load_from_installed_caskfile(path, config: nil, warn: true, api_fallback: true)
      token = token_from_path(path)
      installed_path = Cask.new(token).installed_caskfile
      if installed_path.nil? || path.expand_path != installed_path.expand_path
        raise CaskUnavailableError.new(token, "Not the installed cask metadata file.")
      end

      FromInstalledPathLoader.new(path, api_fallback:).load(config:)
    end

    sig { params(path: Pathname).returns(String) }
    def self.token_from_path(path)
      path.basename(path.extname).basename(".internal").to_s
    end

    # Legacy `.internal.json` files contain full API data rather than the compact installed JSON format.
    sig { params(path: Pathname).returns(T::Boolean) }
    def self.installed_json_caskfile?(path)
      path.extname == ".json" && !path.basename.to_s.end_with?(".internal.json")
    end

    sig { params(path: Pathname).returns(T.nilable(T::Hash[String, T.untyped])) }
    def self.load_installed_json(path)
      return unless installed_json_caskfile?(path)

      json = JSON.parse(path.read)
      json if json.is_a?(Hash)
    rescue JSON::ParserError
      nil
    end

    sig { params(cask_or_token: T.any(Cask, String)).returns(Tab) }
    def self.load_installed_tab(cask_or_token)
      cask = if cask_or_token.is_a?(Cask)
        cask_or_token
      else
        Cask.new(cask_or_token)
      end
      cask.tab
    rescue JSON::ParserError, NoMethodError, TypeError
      Tab.empty
    end

    sig {
      params(
        token:        String,
        tap:          T.nilable(Tap),
        api_fallback: T::Boolean,
      ).returns(T::Array[T::Hash[Symbol, T.anything]])
    }
    def self.resolve_installed_artifacts(token, tap: nil, api_fallback: true)
      return [] unless api_fallback

      begin
        cask = if tap && !tap.core_cask_tap?
          load("#{tap}/#{token}", warn: false)
        elsif (loader = FromAPILoader.try_new(token) || FromNameLoader.try_new(token, warn: false))
          loader.load(config: nil)
        end
        cask&.artifacts_list(uninstall_only: true) || []
      rescue CaskError, Homebrew::UntrustedTapError, MethodDeprecatedError, JSON::ParserError, KeyError,
             ErrorDuringExecution, SystemExit
        []
      end
    end

    sig {
      params(
        path:          Pathname,
        tab:           T.nilable(Tab),
        fallback_cask: T.nilable(Cask),
        config:        T.nilable(Config),
      ).returns(T.nilable(Cask))
    }
    def self.recover_from_installed_caskfile(path, tab: nil, fallback_cask: nil, config: nil)
      # Only installed metadata has the versioned path layout used to rebuild the cask below.
      return if path.dirname.basename.to_s != "Casks"

      # Read any usable receipt, while retaining the current cask as a fallback for missing receipt data.
      token = token_from_path(path)
      tab ||= load_installed_tab(fallback_cask || token)

      # Ruby uninstall flight blocks cannot be represented by installed JSON and must not be approximated.
      return if tab.uninstall_flight_blocks
      return if fallback_cask&.uninstall_flight_blocks?

      # Prefer exact receipt artifacts, then the current cask and finally the current source definition.
      artifacts = tab.uninstall_artifacts.presence
      artifacts ||= fallback_cask.artifacts_list(uninstall_only: true).presence if fallback_cask
      artifacts ||= resolve_installed_artifacts(token, tap: tab.tap)

      # Rebuild the installed version from its metadata directory and retain current source path information.
      api_source = {
        "version"   => path.dirname.dirname.dirname.basename.to_s,
        "artifacts" => artifacts,
      }
      api_source["url_specs"] ||= fallback_cask.to_installed_json_hash["url_specs"] if fallback_cask

      # Prefer the installed JSON's source path because it belongs to the installed version.
      restore_url_specs(path, api_source)

      # Load through the installed-JSON path so reconstructed artifacts have normal installed paths and behaviour.
      recovered_cask = FromAPILoader.new(
        token,
        from_json:               api_source,
        path:,
        from_installed_caskfile: true,
      ).load(config:)
      recovered_cask unless recovered_cask.uninstall_flight_blocks?
    rescue CaskInvalidError, CaskUnavailableError, MethodDeprecatedError, JSON::ParserError
      # Recovery is best effort; callers treat nil as an unavailable installed cask and use their existing fallback.
      nil
    end

    sig { params(path: Pathname, api_source: T::Hash[String, T.untyped]).void }
    private_class_method def self.restore_url_specs(path, api_source)
      if (source_json = load_installed_json(path))
        source_url_specs = source_json["url_specs"]
        api_source["url_specs"] = source_url_specs if source_url_specs.is_a?(Hash)
      end
    end

    # @api private
    # Load a registered tap source file for auditing or CI.
    sig { params(path: T.any(String, Pathname)).returns(Cask) }
    def self.from_tap_path(path)
      tap_path = ::Utils::Path.tap_package_path(Pathname(path), :cask)
      raise CaskUnavailableError.new(path.to_s, "Not a registered tap source file.") unless tap_path

      from_path(tap_path)
    end

    sig {
      params(tapped_token: String, warn: T::Boolean, migrated_from: T::Array[String])
        .returns(T.nilable([String, Tap, T.nilable(Symbol)]))
    }
    def self.tap_cask_token_type(tapped_token, warn:, migrated_from: [])
      return unless (tap_with_token = Tap.with_cask_token(tapped_token))

      tap, token = tap_with_token

      type = nil

      if (new_token = tap.cask_renames[token].presence)
        old_token = tap.core_cask_tap? ? token : tapped_token
        token = new_token
        new_token = tap.core_cask_tap? ? token : "#{tap}/#{token}"
        type = :rename
      elsif (new_tap_name = tap.tap_migrations[token].presence)
        new_tap, new_token = tap.migration_destination(token, new_tap_name, cask: true)
        new_tapped_token = "#{new_tap}/#{new_token}"

        if tapped_token != new_tapped_token
          return if migrated_from.include?(new_tapped_token)

          old_token = tap.core_cask_tap? ? token : tapped_token
          token_tap_type = tap_cask_token_type(
            new_tapped_token, warn: false, migrated_from: [*migrated_from, tapped_token]
          )
          return unless token_tap_type

          token, tap, = token_tap_type
          new_token = new_tap.core_cask_tap? ? token : "#{tap}/#{token}"
          type = :migration
        end
      end

      warn_about_cask_rename(tap, token, new_token, old_token, warn:)

      [token, tap, type]
    end

    sig {
      params(tap: Tap, token: String, new_token: T.nilable(T.any(String, FalseClass)),
             old_token: T.nilable(String), warn: T::Boolean)
        .void
    }
    private_class_method def self.warn_about_cask_rename(tap, token, new_token, old_token, warn:)
      return if !warn || !old_token || !new_token

      destination_exists = find_cask_in_tap(token, tap).exist? ||
                           (tap.core_cask_tap? && CoreCaskTap.instance.use_api? &&
                            Homebrew::API.cask_token?(token))
      opoo "Cask #{old_token} was renamed to #{new_token}." if destination_exists
    end

    sig { params(token: T.any(String, Symbol)).returns(Pathname) }
    def self.default_path(token)
      find_cask_in_tap(token.to_s.downcase, CoreCaskTap.instance)
    end

    sig { params(token: String, tap: Tap).returns(Pathname) }
    def self.find_cask_in_tap(token, tap)
      filename = "#{token}.rb"

      # With the API the sharded path can be computed directly, avoiding
      # building a map of ~8000 `Pathname`s for a single lookup.
      if tap.is_a?(CoreCaskTap) && tap.use_api?
        return tap.new_cask_path(token) if Homebrew::API.cask_token?(token)

        return tap.cask_dir/filename
      end

      tap.cask_files_by_name[token] || (tap.cask_dir/filename)
    end
  end
end
