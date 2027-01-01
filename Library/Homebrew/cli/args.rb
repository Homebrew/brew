# typed: strict
# frozen_string_literal: true

module Homebrew
  module CLI
    class Args
      # Represents a processed option. The array elements are:
      #   0: short option name (e.g. "-d")
      #   1: long option name (e.g. "--debug")
      #   2: option description (e.g. "Print debugging information")
      #   3: whether the option is hidden
      OptionsType = T.type_alias { T::Array[[T.nilable(String), T.nilable(String), String, T::Boolean]] }

      sig { returns(T::Array[String]) }
      attr_reader :options_only, :flags_only, :remaining

      sig { void }
      def initialize
        require "cli/named_args"

        @cli_args = T.let(nil, T.nilable(T::Array[String]))
        @processed_options = T.let([], OptionsType)
        @env_options = T.let([], T::Array[String])
        @options_only = T.let([], T::Array[String])
        @flags_only = T.let([], T::Array[String])
        @cask_options = T.let(false, T::Boolean)
        @table = T.let({}, T::Hash[Symbol, T.untyped])

        # Can set these because they will be overwritten by freeze_named_args!
        # (whereas other values below will only be overwritten if passed).
        @named = T.let(NamedArgs.new(parent: self), NamedArgs)
        @remaining = T.let([], T::Array[String])
      end

      sig { params(remaining_args: T::Array[String]).void }
      def freeze_remaining_args!(remaining_args) = @remaining.replace(remaining_args).freeze

      sig { params(named_args: T::Array[String], cask_options: T::Boolean, without_api: T::Boolean).void }
      def freeze_named_args!(named_args, cask_options:, without_api:)
        @named = NamedArgs.new(
          *named_args.freeze,
          cask_options:,
          flags:         flags_only,
          force_bottle:  @table[:force_bottle?] || false,
          override_spec: @table[:HEAD?] ? :head : nil,
          parent:        self,
          without_api:,
        )
      end

      sig { params(name: Symbol, value: T.untyped).void }
      def set_arg(name, value)
        @table[name] = value
      end

      # This needs its own method because `Kernel#tap` would be called otherwise.
      sig { returns(T.nilable(String)) }
      def tap = @table[:tap]

      sig { params(processed_options: OptionsType, env_options: T::Array[String]).void }
      def freeze_processed_options!(processed_options, env_options: [])
        # Reset cache values reliant on processed_options
        @cli_args = nil

        @processed_options += processed_options
        @processed_options.freeze
        @env_options = env_options.freeze

        @options_only = cli_args.select { it.start_with?("-") }.freeze
        @flags_only = cli_args.select { it.start_with?("--") }.freeze
      end

      sig { returns(NamedArgs) }
      def named
        require "formula"
        @named
      end

      sig { returns(T::Boolean) }
      def no_named? = named.empty?

      sig { returns(T::Boolean) }
      def cask_require_sha?
        !!(@table[:require_sha?] == true && (@table[:force?] != true || @env_options.exclude?("require_sha")))
      end

      sig { returns(T::Array[String]) }
      def build_from_source_formulae
        if @table[:build_from_source?] || @table[:HEAD?] || @table[:build_bottle?]
          named.to_formulae.map(&:full_name)
        else
          []
        end
      end

      sig { returns(T::Array[String]) }
      def include_test_formulae
        if @table[:include_test?]
          named.to_formulae.map(&:full_name)
        else
          []
        end
      end

      sig { params(name: String).returns(T.nilable(String)) }
      def value(name)
        arg_prefix = "--#{name}="
        flag_with_value = flags_only.find { |arg| arg.start_with?(arg_prefix) }
        return unless flag_with_value

        flag_with_value.delete_prefix(arg_prefix)
      end

      sig { params(metadata_only: T::Boolean).returns(Context::ContextStruct) }
      def context(metadata_only: Context.current.metadata_only?)
        Context::ContextStruct.new(debug: debug?, quiet: quiet?, verbose: verbose?, metadata_only:)
      end

      sig { returns(T.nilable(Symbol)) }
      def only_formula_or_cask
        if @table[:formula?] && !@table[:cask?]
          :formula
        elsif @table[:cask?] && !@table[:formula?]
          :cask
        end
      end

      sig { params(allow_all: T::Boolean).returns(T::Array[[Symbol, Symbol]]) }
      def os_arch_combinations(allow_all: true)
        # `--all-platforms` is equivalent to `--os=all --arch=all`.
        all_platforms = @table[:all_platforms?]

        os_sym = all_platforms ? :all : @table[:os]&.to_sym
        oses = requested_oses(os_sym, allow_all:)

        arch_sym = all_platforms ? :all : @table[:arch]&.to_sym
        arches = if arch_sym.nil?
          [SimulateSystem.current_arch]
        elsif arch_sym == :all && allow_all
          OnSystem::ARCH_OPTIONS
        elsif OnSystem::ARCH_OPTIONS.include?(arch_sym)
          [arch_sym]
        else
          arch_choices = OnSystem::ARCH_OPTIONS.sort
          arch_choices << :all if allow_all
          raise UsageError, "`--arch` does not accept #{arch_sym.to_s.inspect}.\n" \
                            "Use #{Utils::Text.to_sentence(arch_choices, conjunction: "or")}."
        end

        oses.product(arches)
      end

      private

      sig { params(os_sym: T.nilable(Symbol), allow_all: T::Boolean).returns(T::Array[Symbol]) }
      def requested_oses(os_sym, allow_all:)
        if os_sym.nil?
          [SimulateSystem.current_os]
        elsif os_sym == :all && allow_all
          OnSystem::ALL_OS_OPTIONS
        elsif os_sym == :macos || OnSystem::ALL_OS_OPTIONS.include?(os_sym)
          [os_sym]
        else
          os_choices = OnSystem::BASE_OS_OPTIONS.dup
          os_choices << :all if allow_all
          raise UsageError, "`--os` does not accept #{os_sym.to_s.inspect}.\n" \
                            "Use #{os_choices.join(", ")} or one of the following macOS versions.\n  " \
                            "#{MacOSVersion::SYMBOLS.keys.join(", ")}"
        end
      end

      sig { params(option: String).returns(String) }
      def option_to_name(option)
        option.sub(/\A--?/, "")
              .tr("-", "_")
      end

      sig { returns(T::Array[String]) }
      def cli_args
        @cli_args ||= @processed_options.filter_map do |short, long|
          option = long || short
          next if option.nil?

          switch = :"#{option_to_name(option)}?"
          flag = option_to_name(option).to_sym
          if @table[switch] == true || @table[flag] == true
            option
          elsif @table[flag].instance_of? String
            "#{option}=#{@table[flag]}"
          elsif @table[flag].instance_of? Array
            option_values = @table[flag].join(",")
            "#{option}=#{option_values}"
          end
        end.freeze
      end
    end
  end
end
