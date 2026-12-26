# typed: strict
# frozen_string_literal: true

require "bundle_version"
require "cask/cask_base"
require "cask/cask_loader"
require "cask/config"
require "cask/dsl"
require "cask/metadata"
require "cask/tab"
require "utils/output"
require "utils/path"
require "api_hashable"
require "trust"
require "tmpdir"

# Cask package definitions and installation.
module Cask
  # An instance of a cask.
  class Cask
    extend APIHashable
    extend ::Utils::Output::Mixin
    include Metadata

    # The unique identifier for this {Cask}, used to refer to it in commands
    # and tap paths.
    # e.g. `firefox`
    #
    # @api public
    sig { returns(String) }
    attr_reader :token

    # The configuration of this {Cask}.
    #
    # @api internal
    sig { returns(Config) }
    attr_reader :config

    sig { returns(T.nilable(Pathname)) }
    attr_reader :sourcefile_path

    sig { returns(T.nilable(String)) }
    attr_reader :source

    sig { returns(Config) }
    attr_reader :default_config

    sig { returns(T.nilable(CaskLoader::ILoader)) }
    attr_reader :loader

    sig { returns(T.nilable(Tap)) }
    attr_reader :tap

    sig { returns(T.nilable(Pathname)) }
    attr_accessor :download

    sig { params(temp: T.nilable(Pathname)).void }
    attr_writer :temp

    sig { returns(T::Boolean) }
    attr_accessor :allow_reassignment

    sig {
      params(
        token:                    String,
        sourcefile_path:          T.nilable(Pathname),
        source:                   T.nilable(String),
        tap:                      T.nilable(Tap),
        loaded_from_api:          T::Boolean,
        loaded_from_internal_api: T::Boolean,
        loaded_from_metadata:     T::Boolean,
        api_source:               T.nilable(T::Hash[String, T.untyped]),
        config:                   T.nilable(Config),
        allow_reassignment:       T::Boolean,
        loader:                   T.nilable(CaskLoader::ILoader),
        block:                    T.nilable(T.proc.bind(DSL).void),
      ).void
    }
    def initialize(token, sourcefile_path: nil, source: nil, tap: nil, loaded_from_api: false,
                   loaded_from_internal_api: false, loaded_from_metadata: false, api_source: nil, config: nil,
                   allow_reassignment: false, loader: nil, &block)
      @old_tokens = T.let(nil, T.nilable(T::Array[String]))
      @new_download_sha = T.let(nil, T.nilable(String))
      @ruby_source_checksum = T.let(nil, T.nilable(T::Hash[Symbol, T.nilable(String)]))

      @token = token
      @sourcefile_path = sourcefile_path
      @source = source
      @tap = tap
      @allow_reassignment = allow_reassignment
      @loaded_from_api = loaded_from_api
      @loaded_from_internal_api = loaded_from_internal_api
      @loaded_from_metadata = loaded_from_metadata
      @api_source = api_source
      @language_evaluator = T.let(nil, T.nilable(T.proc.params(languages: T::Array[String]).returns(T.nilable(String))))
      @loader = loader
      @temp = T.let(nil, T.nilable(Pathname))
      # Sorbet has trouble with bound procs assigned to instance variables:
      # https://github.com/sorbet/sorbet/issues/6843
      @block = T.let(block, T.untyped)

      default_config = config || Config.new
      @default_config = T.let(default_config, Config)

      resolved_config = if config_path.exist?
        Config.from_json(File.read(config_path), ignore_invalid_keys: true)
      else
        @default_config
      end
      @config = T.let(resolved_config, Config)
      refresh
    end

    sig { returns(T.nilable(T::Hash[String, T.untyped])) }
    attr_reader :api_source

    def_delegators :@dsl, *(::Cask::DSL::DSL_METHODS - [:language])

    sig {
      params(
        args:    String,
        default: T::Boolean,
        block:   T.nilable(T.proc.returns(String)),
      ).returns(T.nilable(String))
    }
    def language(*args, default: false, &block)
      return @language_evaluator.call(config.languages) if args.empty? && block.nil? && @language_evaluator

      dsl!.language(*args, default:, &block)
    end

    sig { returns(DSL::Caveats) }
    def caveats_object = dsl!.caveats_object

    # The string representation of this {Cask}, returning its {#token}.
    #
    # @api public
    sig { returns(String) }
    def to_s = token

    sig { returns(String) }
    def inspect
      "#<Cask #{token}#{sourcefile_path&.to_s&.prepend(" ")}>"
    end

    sig { returns(Integer) }
    def hash
      token.hash
    end

    sig { params(other: T.untyped).returns(T::Boolean) }
    def eql?(other)
      instance_of?(other.class) && token == other.token
    end
    alias == eql?
  end

  require_relative "cask/loading"
  require_relative "cask/installation"
  require_relative "cask/platform"
  require_relative "cask/pinning"
  require_relative "cask/temporary"
  require_relative "cask/names"
  require_relative "cask/outdated"
  require_relative "cask/source"
  require_relative "cask/variations"
  require_relative "cask/auto_updates"
end
