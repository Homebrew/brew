# typed: strict
# frozen_string_literal: true

module Homebrew
  module CLI
    class Parser
      private

      sig { params(names: T::Array[String], value: T.untyped, from: Symbol).void }
      def set_switch(names, value:, from:)
        names.each do |name|
          option_name = option_to_name(name)
          @switch_sources[option_name] = from
          @option_sources[option_name] = from
          @option_types[option_name] ||= :switch
          set_args_method(:"#{option_name}?", value)
        end
      end

      sig { params(names: T::Array[String]).void }
      def disable_switch(names)
        names.each do |name|
          result = if name.start_with?("--[no-]")
            nil
          else
            false
          end
          set_args_method(:"#{option_to_name(name)}?", result)
        end
      end

      sig {
        params(names: T::Array[String], description: String, type: Symbol, hidden: T::Boolean,
               subcommands: T.nilable(T.any(String, T::Array[String]))).void
      }
      def process_option(names, description, type:, hidden: false, subcommands: nil)
        option, = @parser.make_switch([*names, description])
        display_subcommands = effective_subcommands(subcommands)
        option_lists = [[@processed_options, @processed_option_summaries]]
        (display_subcommands.presence || [nil]).each do |subcommand_name|
          processed_options = @processed_options_by_subcommand[subcommand_name] ||= []
          summaries = @processed_option_summaries_by_subcommand[subcommand_name] ||= []
          option_lists << [processed_options, summaries]
        end

        option_lists.each do |processed_options, summaries|
          if option.long.first.present?
            processed_options.reject! { |existing| existing.second == option.long.first }
            summaries.reject! { |existing,| existing.long.first == option.long.first }
          end
          processed_options << [option.short.first, option.long.first, option.desc.first, hidden]
          summaries << [option, hidden]
        end

        names.each do |name|
          option_name = option_to_name(name)
          @option_types[option_name] = type
          # Global options are accepted everywhere, so a subcommand block
          # re-declaring one (e.g. for a custom description) must not constrain it.
          next if global_option?(option_name)

          next if display_subcommands.blank?

          @option_subcommands[option_name] = @option_subcommands.fetch(option_name, []) | display_subcommands
        end
        initialise_option(names, type)

        return if hidden
        return if self.class.global_options.include? [option.short.first, option.long.first, option.desc.first]

        @non_global_processed_options << [option.long.first || option.short.first, type]
      end

      sig { params(names: T::Array[String], type: Symbol).void }
      def initialise_option(names, type)
        if type == :switch
          disable_switch(names)
        else
          names.each do |name|
            set_args_method(option_to_name(name).to_sym, nil)
          end
        end
      end

      sig { params(name: String).returns(T::Boolean) }
      def global_option?(name)
        self.class.global_options.any? do |short, long, _desc|
          option_to_name(short) == name || option_to_name(long) == name
        end
      end

      sig { params(argv: T::Array[String]).returns([T::Array[String], T::Array[String]]) }
      def split_non_options(argv)
        if (sep = argv.index("--"))
          [argv.take(sep), argv.drop(sep + 1)]
        else
          [argv, []]
        end
      end

      sig { params(env: T.nilable(T.any(String, Symbol))).returns(T.untyped) }
      def value_for_env(env)
        return if env.blank?

        method_name = :"#{env}?"
        if Homebrew::EnvConfig.respond_to?(method_name)
          Homebrew::EnvConfig.public_send(method_name)
        else
          ENV.fetch("HOMEBREW_#{env.upcase}", nil)
        end
      end
    end
  end
end
