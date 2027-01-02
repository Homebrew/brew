# typed: strict
# frozen_string_literal: true

module Cask
  class Cask
    sig { params(core_tokens: T::Array[String]).returns(T::Array[Cask]) }
    def self.all(core_tokens: CoreCaskTap.instance.cask_tokens)
      # Load core casks from tokens so they load from the API when the core cask is not tapped.
      tokens_and_files = core_tokens
      tokens_and_files += Tap.reject(&:core_cask_tap?)
                             .flat_map(&:cask_files)
                             .then { |files| Homebrew::Trust.trusted_cask_files(files) }
      tokens_and_files.filter_map do |token_or_file|
        if token_or_file.is_a?(String)
          CaskLoader.load_from_name(token_or_file)
        else
          CaskLoader.from_path(token_or_file)
        end
      rescue CaskUnavailableError, CaskInvalidError => e
        # Keep partial results but let callers such as test-bot detect incomplete metadata.
        Homebrew.failed = true if Context.current.metadata_only?
        opoo e.message

        nil
      end
    end

    sig { returns(T::Boolean) }
    def loaded_from_api? = @loaded_from_api

    sig { returns(T::Boolean) }
    def loaded_from_internal_api? = @loaded_from_internal_api

    # Whether this cask was loaded from installed metadata.
    sig { returns(T::Boolean) }
    def loaded_from_metadata? = @loaded_from_metadata

    sig { returns(T.any(String, Pathname)) }
    def reloadable_ref
      return full_name if loaded_from_api?

      sourcefile_path || raise("unexpected nil cask sourcefile_path")
    end

    sig { params(config: Config).void }
    def config=(config)
      @config = config

      refresh
    end

    # Return an independent cask for the current system, reusing its parsed Ruby.
    # @api internal
    sig { params(config: Config).returns(Cask) }
    def refresh_copy(config: self.config)
      ENV.clear_sensitive_environment_for_eval! do
        copy = if loaded_from_metadata?
          metadata_loader = loader
          CaskLoader.load_from_installed_caskfile(
            sourcefile_path || raise("unexpected nil cask sourcefile_path"), config:,
            api_fallback: !metadata_loader.is_a?(CaskLoader::FromAPILoader) || metadata_loader.api_fallback
          )
        elsif loaded_from_api?
          CaskLoader.load(full_name, config:)
        else
          self.class.new(token, sourcefile_path:, source:, tap:, config:, allow_reassignment:, &@block)
        end
        copy.config = config unless copy.config.equal?(config)
        copy
      end
    end

    sig { void }
    def refresh
      @dsl = T.let(DSL.new(self), T.nilable(DSL))
      return unless @block

      dsl!.instance_eval(&@block)
      dsl!.language_eval
    rescue NoMethodError => e
      raise CaskInvalidError.new(token, e.message), e.backtrace
    end

    # Refresh the cask as evaluated on `tag` and yield. Returns `nil` instead of
    # raising when the cask has `on_system` blocks that omit the tag.
    sig {
      type_parameters(:U)
        .params(tag: ::Utils::Bottles::Tag, _block: T.proc.returns(T.type_parameter(:U)))
        .returns(T.nilable(T.type_parameter(:U)))
    }
    def refresh_for_tag(tag, &_block)
      Homebrew::SimulateSystem.with(os: tag.system, arch: tag.arch) do
        refresh
        yield
      end
    rescue CaskInvalidError, CaskUnreadableError
      raise unless on_system_blocks_exist?

      nil
    end

    private

    sig { returns(DSL) }
    def dsl!
      @dsl || raise("unexpected nil @dsl")
    end
  end
end
