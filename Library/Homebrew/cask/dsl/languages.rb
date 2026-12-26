# typed: strict
# frozen_string_literal: true

module Cask
  class DSL
    # NOTE: Using `WithoutRuntime` to avoid Sorbet wrapping this method,
    # which would interfere with `caller_locations` in methods like `url`.
    T::Sig::WithoutRuntime.sig {
      type_parameters(:U).params(
        stanza:        Symbol,
        should_return: T::Boolean,
        _block:        T.proc.returns(T.all(BasicObject, T.type_parameter(:U))),
      ).returns(T.type_parameter(:U))
    }
    def set_unique_stanza(stanza, should_return, &_block)
      return instance_variable_get(:"@#{stanza}") if should_return

      unless @cask.allow_reassignment
        if !instance_variable_get(:"@#{stanza}").nil? && !in_on_system_block?
          raise CaskInvalidError.new(cask, "'#{stanza}' stanza may only appear once.")
        end

        if instance_variable_get(:"@#{stanza}_set_in_block") && in_on_system_block?
          raise CaskInvalidError.new(cask, "'#{stanza}' stanza may only be overridden once.")
        end
      end

      instance_variable_set(:"@#{stanza}_set_in_block", true) if in_on_system_block?
      instance_variable_set(:"@#{stanza}", yield)
    rescue CaskInvalidError
      raise
    rescue => e
      raise CaskInvalidError.new(cask, "'#{stanza}' stanza failed with: #{e}")
    end

    # Specifies language-specific values for the cask.
    #
    # @api public
    sig {
      params(
        args:    String,
        default: T::Boolean,
        block:   T.nilable(T.proc.returns(String)),
      ).returns(T.nilable(String))
    }
    def language(*args, default: false, &block)
      if args.empty?
        language_eval
      elsif block
        @language_blocks[args] = block

        return unless default

        if !@cask.allow_reassignment && @language_blocks.default.present?
          raise CaskInvalidError.new(cask, "Only one default language may be defined.")
        end

        @language_blocks.default = block
        nil
      else
        raise CaskInvalidError.new(cask, "No block given to language stanza.")
      end
    end

    sig { returns(T.nilable(String)) }
    def language_eval
      return @language_eval unless @language_eval.nil?

      return @language_eval = nil if @language_blocks.empty?

      if (language_blocks_default = @language_blocks.default).nil?
        raise CaskInvalidError.new(cask, "No default language specified.")
      end

      locales = cask.config
                    .languages
                    .filter_map do |language|
                      Locale.parse(language)
                    rescue Locale::ParserError
                      nil
                    end

      locales.each do |locale|
        key = T.cast(locale.detect(@language_blocks.keys), T.nilable(T::Array[String]))
        next if key.nil? || (language_block = @language_blocks[key]).nil?

        return @language_eval = language_block.call
      end

      @language_eval = language_blocks_default.call
    end

    sig { returns(T::Array[String]) }
    def languages
      @language_blocks.keys.flatten
    end

    sig { returns(T::Array[T::Array[String]]) }
    def language_groups
      @language_blocks.keys
    end

    sig { returns(T.nilable(T::Array[String])) }
    def default_language_group
      default_language_block = @language_blocks.default
      return if default_language_block.nil?

      @language_blocks.key(default_language_block)
    end
  end
end
