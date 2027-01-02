# typed: strict
# frozen_string_literal: true

require "extend/array"
require "rubocops/shared/helper_functions"
require "shellwords"

module RuboCop
  module Cop
    module Homebrew
      # https://github.com/ruby/ruby/blob/v2_6_3/process.c#L2430-L2460
      SHELL_BUILTINS = %w[
        !
        .
        :
        break
        case
        continue
        do
        done
        elif
        else
        esac
        eval
        exec
        exit
        export
        fi
        for
        if
        in
        readonly
        return
        set
        shift
        then
        times
        trap
        unset
        until
        while
      ].freeze
      private_constant :SHELL_BUILTINS

      # https://github.com/ruby/ruby/blob/v2_6_3/process.c#L2495
      SHELL_METACHARACTERS = %W[* ? { } [ ] < > ( ) ~ & | \\ $ ; ' ` " \n #].freeze
      private_constant :SHELL_METACHARACTERS

      # This cop makes sure that shell command arguments are separated.
      class ShellCommands < Base
        include HelperFunctions
        extend AutoCorrector

        MSG = "Separate `%<method>s` commands into `%<good_args>s`"

        TARGET_METHODS = [
          [nil, :system],
          [nil, :safe_system],
          [nil, :quiet_system],
          [:Utils, :popen_read],
          [:Utils, :popen_read_text],
          [:Utils, :safe_popen_read],
          [:Utils, :popen_write],
          [:Utils, :safe_popen_write],
        ].freeze
        private_constant :TARGET_METHODS

        restrict_on_send = TARGET_METHODS.map(&:second).uniq
        RESTRICT_ON_SEND = T.let(restrict_on_send.freeze, T::Array[T.nilable(Symbol)])

        sig { params(node: RuboCop::AST::SendNode).void }
        def on_send(node)
          target = TARGET_METHODS.find { |_, method| method && node.method?(method) }
          return unless target

          target_class, target_method = target
          target_receivers = target_classes(target_class)
          return unless target_receivers.include?(node.receiver)

          return unless (first_arg = single_command_argument(node))

          first_arg_str = string_content(first_arg)
          stripped_first_arg_str = string_content(first_arg, strip_dynamic: true)

          split_args = first_arg_str.shellsplit
          return if split_args.count <= 1

          # Only separate when no shell metacharacters are present
          command = split_args.fetch(0)
          return if SHELL_BUILTINS.any?(command)
          return if command.include?("=")
          return if SHELL_METACHARACTERS.any? { |meta| stripped_first_arg_str.include?(meta) }

          good_args = split_args.map { |arg| "\"#{arg}\"" }.join(", ")
          method_string = if target_class
            "#{target_class}.#{target_method}"
          else
            target_method.to_s
          end
          add_offense(first_arg, message: format(MSG, method: method_string, good_args:)) do |corrector|
            corrector.replace(first_arg, good_args)
          end
        end

        private

        sig { params(target_class: T.nilable(Symbol)).returns(T::Array[T.nilable(RuboCop::AST::Node)]) }
        def target_classes(target_class)
          if target_class.nil?
            [nil, s(:const, nil, :Kernel), s(:const, nil, :Homebrew)]
          else
            [s(:const, nil, target_class)]
          end
        end

        sig { params(node: RuboCop::AST::SendNode).returns(T.nilable(RuboCop::AST::Node)) }
        def single_command_argument(node)
          first_arg = node.first_argument
          arg_count = node.arguments.count
          if first_arg&.hash_type? # popen methods allow env hash
            first_arg = node.arguments.second
            arg_count -= 1
          end
          last_arg = node.last_argument
          arg_count -= 1 if arg_count > 1 && last_arg.is_a?(RuboCop::AST::HashNode) && !last_arg.braces?
          first_arg if arg_count < 2
        end
      end

      # This cop disallows shell metacharacters in `exec` calls.
      class ExecShellMetacharacters < Base
        include HelperFunctions

        MSG = "Don't use shell metacharacters in `exec`. " \
              "Implement the logic in Ruby instead, using methods like `$stdout.reopen`."

        RESTRICT_ON_SEND = [:exec].freeze

        # Only calls with no receiver or a `Kernel` receiver are checked, so never `csend` nodes.
        # rubocop:disable InternalAffairs/OnSendWithoutOnCSend
        sig { params(node: RuboCop::AST::SendNode).void }
        def on_send(node)
          return if node.receiver.present? && node.receiver != s(:const, nil, :Kernel)

          argument, *others = node.arguments
          return if argument.nil? || others.any?

          stripped_arg_str = string_content(argument, strip_dynamic: true)
          command = string_content(argument).shellsplit.first

          return if SHELL_BUILTINS.none?(command) &&
                    !command&.include?("=") &&
                    SHELL_METACHARACTERS.none? { |meta| stripped_arg_str.include?(meta) }

          add_offense(argument)
        end
        # rubocop:enable InternalAffairs/OnSendWithoutOnCSend
      end
    end
  end
end
