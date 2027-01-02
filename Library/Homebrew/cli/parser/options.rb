# typed: strict
# frozen_string_literal: true

module Homebrew
  module CLI
    class Parser
      sig {
        params(names: String, description: T.nilable(String), env: T.untyped,
               depends_on: T.nilable(String), method: Symbol,
               hidden: T::Boolean, replacement: T.nilable(T.any(String, FalseClass)),
               odeprecated: T::Boolean, odisabled: T::Boolean,
               subcommands: T.nilable(T.any(String, T::Array[String]))).void
      }
      def switch(*names, description: nil, env: nil,
                 depends_on: nil, method: :on,
                 hidden: false, replacement: nil,
                 odeprecated: false, odisabled: false,
                 subcommands: nil)
        global_switch = names.first.is_a?(Symbol)
        return if global_switch

        hidden = true if odisabled || odeprecated

        description = option_description(description, names, hidden:)
        env, counterpart = env
        description += env_option_description(env, counterpart, hidden:)
        process_option(names, description, type: :switch, hidden:, subcommands:)

        @parser.public_send(method, *names, *wrap_option_desc(description)) do |value|
          # This odeprecated should stick around indefinitely.
          replacement_string = replacement if replacement
          if odeprecated || odisabled
            odeprecated "the `#{names.first}` switch", replacement_string, disable: odisabled
          end
          value = true if names.none? { |name| name.start_with?("--[no-]") }

          set_switch(names, value:, from: :args)
        end

        names.each do |name|
          set_constraints(name, depends_on:, subcommands:)
        end

        env_value = value_for_env(env)
        value = env_value&.present?
        set_switch(names, value:, from: :env) unless value.nil?
      end
      alias switch_option switch

      sig {
        params(name: String, description: T.nilable(String), hidden: T::Boolean,
               subcommands: T.nilable(T.any(String, T::Array[String]))).void
      }
      def comma_array(name, description: nil, hidden: false, subcommands: nil)
        name = name.chomp "="
        description = option_description(description, [name], hidden:)
        process_option([name], description, type: :comma_array, hidden:, subcommands:)
        @parser.on(name, OptionParser::REQUIRED_ARGUMENT, Array, *wrap_option_desc(description)) do |list|
          option_name = option_to_name(name)
          @option_sources[option_name] = :args
          @option_types[option_name] ||= :comma_array
          set_args_method(option_name.to_sym, list)
        end
      end

      sig {
        params(names: String, description: T.nilable(String), replacement: T.nilable(T.any(Symbol, String)),
               depends_on: T.nilable(String), hidden: T::Boolean, odeprecated: T::Boolean, odisabled: T::Boolean,
               subcommands: T.nilable(T.any(String, T::Array[String]))).void
      }
      def flag(*names, description: nil, replacement: nil, depends_on: nil, hidden: false, odeprecated: false,
               odisabled: false, subcommands: nil)
        required, flag_type = if names.any? { |name| name.end_with? "=" }
          [OptionParser::REQUIRED_ARGUMENT, :required_flag]
        else
          [OptionParser::OPTIONAL_ARGUMENT, :optional_flag]
        end
        names.map! { |name| name.chomp "=" }
        hidden = true if odeprecated || odisabled
        description = option_description(description, names, hidden:)
        if odisabled
          replacement_note = replacement.present? ? "; replaced by #{replacement}" : ""
          description += " (disabled#{replacement_note})"
        else
          process_option(names, description, type: flag_type, hidden:, subcommands:)
        end
        @parser.on(*names, *wrap_option_desc(description), required) do |option_value|
          # This odisabled should stick around indefinitely.
          odeprecated "the `#{names.first}` flag", replacement, disable: odisabled if odeprecated || odisabled
          names.each do |name|
            option_name = option_to_name(name)
            @option_sources[option_name] = :args
            @option_types[option_name] ||= flag_type
            set_args_method(option_name.to_sym, option_value)
          end
        end

        names.each do |name|
          set_constraints(name, depends_on:, subcommands:)
        end
      end

      sig { params(name: Symbol, value: T.untyped).void }
      def set_args_method(name, value)
        @args.set_arg(name, value)
        return if @args.respond_to?(name)

        @args.define_singleton_method(name) do
          # We cannot reference the ivar directly due to https://github.com/sorbet/sorbet/issues/8106
          instance_variable_get(:@table).fetch(name)
        end
      end

      private

      sig {
        params(env: T.nilable(T.any(String, Symbol)), counterpart: T.nilable(String), hidden: T::Boolean)
          .returns(String)
      }
      def env_option_description(env, counterpart, hidden:)
        return "" if !env || @non_global_processed_options.empty? || hidden

        variable = "HOMEBREW_#{env.upcase}"
        return "" if Homebrew::EnvConfig.hidden?(Homebrew::EnvConfig::ENVS.fetch(variable.to_sym, {}))

        affix = counterpart ? " and `#{counterpart}` is passed." : "."
        " Enabled by default if `$#{variable}` is set#{affix}"
      end
    end
  end
end
