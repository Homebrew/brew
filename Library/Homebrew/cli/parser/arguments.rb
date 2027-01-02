# typed: strict
# frozen_string_literal: true

module Homebrew
  module CLI
    class Parser
      sig { params(options: String).returns(T::Array[T::Array[String]]) }
      def conflicts(*options)
        return @conflicts if options.empty?

        @conflicts << options.map { |option| option_to_name(option) }
      end

      sig { params(option: String).returns(String) }
      def option_to_name(option) = self.class.option_to_name(option)

      sig { params(name: String).returns(String) }
      def name_to_option(name)
        if name.length == 1
          "-#{name}"
        else
          "--#{name.tr("_", "-")}"
        end
      end

      sig { params(description: T.nilable(String), names: T::Array[String], hidden: T::Boolean).returns(String) }
      def option_description(description, names, hidden: false)
        return HIDDEN_DESC_PLACEHOLDER if hidden
        return description if description.present?

        names.map { |name| name.to_s.sub(/\A--?/, "").tr("-", " ") }.max || ""
      end

      sig {
        params(argv: T::Array[String], ignore_invalid_options: T::Boolean)
          .returns([T::Array[String], T::Array[String]])
      }
      def parse_remaining(argv, ignore_invalid_options: false)
        i = 0
        remaining = []

        argv, non_options = split_non_options(argv)
        allow_commands = Array(@named_args_type).include?(:command)

        while i < argv.count
          begin
            begin
              arg = argv[i]

              remaining << arg unless @parser.parse([arg]).empty?
            rescue OptionParser::MissingArgument
              raise if i + 1 >= argv.count

              args = argv[i..(i + 1)]
              @parser.parse(args)
              i += 1
            end
          rescue OptionParser::InvalidOption
            if ignore_invalid_options || (allow_commands && arg && Commands.path(arg))
              remaining << arg
            else
              $stderr.puts generate_help_text
              raise
            end
          end

          i += 1
        end

        [remaining, non_options]
      end

      sig { void }
      def set_default_options; end

      sig { void }
      def validate_options; end

      sig {
        params(
          type:        ArgType,
          number:      T.nilable(Integer),
          min:         T.nilable(Integer),
          max:         T.nilable(Integer),
          without_api: T::Boolean,
        ).void
      }
      def named_args(type = nil, number: nil, min: nil, max: nil, without_api: false)
        raise ArgumentError, "Do not specify both `number` and `min` or `max`" if number && (min || max)

        min = max = number if number

        if type == :none && (min || max)
          raise ArgumentError, "Do not specify both `number`, `min` or `max` with `named_args :none`"
        end

        if @current_subcommands.present?
          @current_subcommands.each do |subcommand_name|
            subcommand = subcommand_for_name(subcommand_name)
            raise ArgumentError, "unknown subcommand: #{subcommand_name}" if subcommand.nil?

            subcommand.named_args_type = type
            if type == :none
              subcommand.max_named_args = 0
            elsif min || max
              subcommand.min_named_args = min
              subcommand.max_named_args = max
            end
            subcommand.named_args_without_api = without_api
          end
          return
        end

        @named_args_type = type

        set_named_args_bounds(type, min, max)

        @named_args_without_api = without_api
      end

      private

      sig {
        params(type: T.nilable(T.any(T::Array[String], Symbol, T::Array[Symbol])), min: T.nilable(Integer),
               max: T.nilable(Integer))
          .void
      }
      def set_named_args_bounds(type, min, max)
        if type == :none
          @max_named_args = 0
        elsif min || max
          @min_named_args = min
          @max_named_args = max
        end
      end
    end
  end
end
