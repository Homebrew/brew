# typed: strict
# frozen_string_literal: true

require "cask/utils"

module Cask
  class DSL
    # Class corresponding to the `caveats` stanza.
    #
    # Each method should handle output, following the
    # convention of at least one trailing blank line so that the user
    # can distinguish separate caveats.
    #
    # The return value of the last method in the block is also sent
    # to the output by the caller, but that feature is only for the
    # convenience of cask authors.
    class Caveats < Base
      # Built-in caveats that have runtime conditions (arch, prefix, etc.)
      # and should not be pre-serialized into the API JSON string.
      CONDITIONAL_CAVEATS = [:requires_rosetta, :files_in_usr_local].freeze

      sig { params(args: T.anything).void }
      def initialize(*args)
        super
        @built_in_caveats = T.let({}, T::Hash[T::Array[T.any(String, Symbol)], String])
        @custom_caveats = T.let([], T::Array[String])
        @discontinued = T.let(false, T::Boolean)
        @invoked_caveats = T.let(Set.new, T::Set[Symbol])
      end

      sig { returns(T::Array[Symbol]) }
      def self.caveat_names
        @caveat_names ||= T.let([], T.nilable(T::Array[Symbol]))
      end

      sig {
        params(name: Symbol, block: T.proc.bind(Caveats).void).void
      }
      def self.caveat(name, &block)
        caveat_names << name
        define_method(name) do |*args|
          T.bind(self, Caveats)
          key = [name, *args]
          invoked_caveats.add(name)
          text = instance_exec(*args, &block)
          built_in_caveats[key] = text if text
          :built_in_caveat
        end
      end

      private_class_method :caveat

      sig { returns(T::Boolean) }
      def discontinued? = @discontinued

      sig { returns(String) }
      def to_s
        (@custom_caveats + @built_in_caveats.values).join("\n")
      end

      # Returns caveats text excluding conditional built-in caveats.
      # Used when serializing caveats for the JSON API so that conditional
      # caveats (like requires_rosetta) are not pre-baked into the string.
      sig { returns(String) }
      def to_s_without_conditional
        unconditional = @built_in_caveats.reject do |key, _|
          name = key.first
          name && CONDITIONAL_CAVEATS.include?(name)
        end
        (@custom_caveats + unconditional.values).join("\n")
      end

      sig { params(name: Symbol).returns(T::Boolean) }
      def invoked?(name)
        @invoked_caveats.include?(name)
      end

      # Override `puts` to collect caveats.
      sig { params(args: String).returns(Symbol) }
      def puts(*args)
        @custom_caveats += args
        :built_in_caveat
      end

      sig { params(block: T.proc.bind(Caveats).returns(T.nilable(T.any(Symbol, String)))).void }
      def eval_caveats(&block)
        result = instance_eval(&block)
        return unless result
        return if result == :built_in_caveat

        @custom_caveats << result.to_s.sub(/\s*\Z/, "\n")
      end

      private

      # These attrs are required as a workaround for https://github.com/sorbet/sorbet/issues/8106

      sig { returns(T::Set[Symbol]) }
      attr_reader :invoked_caveats

      sig { returns(T::Hash[T::Array[T.any(String, Symbol)], String]) }
      attr_reader :built_in_caveats
    end

    require_relative "caveats/messages"
  end
end
