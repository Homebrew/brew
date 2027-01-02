# typed: strong
# frozen_string_literal: true

require "cli/parser"
require "shell_command"
require "utils/output"

module Homebrew
  # Subclass this to implement a `brew` command. This is preferred to declaring a named function in the `Homebrew`
  # module, because:
  #
  # - Each Command lives in an isolated namespace.
  # - Each Command implements a defined interface.
  # - `args` is available as an instance method and thus does not need to be passed as an argument to helper methods.
  # - Subclasses no longer need to reference `CLI::Parser` or parse args explicitly.
  #
  # To subclass, implement a `run` method and provide a `cmd_args` block to document the command and its allowed args.
  # To generate method signatures for command args, run `brew typecheck --update`.
  #
  # @api public
  class AbstractCommand
    extend T::Helpers
    include Utils::Output::Mixin

    abstract!

    # Temporary exceptions for commands that still need package actions or declarations
    # that Prism cannot represent. Retire these as each operation moves to a sandboxed child.
    PACKAGE_CODE_COMMANDS = %w[
      install reinstall upgrade uninstall untap autoremove migrate postinstall fetch services bundle version-install
      readall audit bottle test-bot livecheck bump
      generate-cask-feeds generate-formula-feeds ruby irb
    ].freeze
    private_constant :PACKAGE_CODE_COMMANDS

    # Apply the same restrictions when a command runs inside another command or a test.
    module PackageContext
      extend T::Helpers
      include Context

      requires_ancestor { AbstractCommand }

      sig { void }
      def run
        return super unless metadata_only?

        with_context(metadata_only: true) { super }
      end
    end
    private_constant :PackageContext

    class << self
      sig { returns(T.nilable(T.class_of(CLI::Args))) }
      attr_reader :args_class

      sig { returns(String) }
      def command_name
        require "utils"

        class_name = name
        raise TypeError, "anonymous commands do not have names" if class_name.nil?

        Utils.underscore(class_name.split("::").fetch(-1))
             .tr("_", "-")
             .delete_suffix("-cmd")
      end

      # @return the AbstractCommand subclass associated with the brew CLI command name.
      sig { params(name: String).returns(T.nilable(T.class_of(AbstractCommand))) }
      def command(name) = subclasses.find { it.command_name == name }

      sig { returns(T::Boolean) }
      def dev_cmd? = name.to_s.start_with?("Homebrew::DevCmd")

      sig { returns(T::Boolean) }
      def ruby_cmd? = !include?(Homebrew::ShellCommand)

      sig { returns(CLI::Parser) }
      def parser = CLI::Parser.new(self, &@parser_block)

      private

      # The description and arguments of the command should be defined within this block.
      #
      # @api public
      sig { params(block: T.proc.bind(CLI::Parser).void).void }
      def cmd_args(&block)
        @parser_block = T.let(block, T.nilable(T.proc.void))
        args_class = const_set(:Args, Class.new(CLI::Args))
        @args_class = T.let(args_class, T.nilable(T.class_of(CLI::Args)))
      end
    end

    sig { returns(CLI::Args) }
    attr_reader :args

    sig { params(argv: T::Array[String], formula: T.nilable(Formula)).void }
    def initialize(argv = ARGV.freeze, formula: nil)
      parsed_args = self.class.parser.parse(argv, formula:)
      @args = T.let(parsed_args, CLI::Args)
      extend PackageContext
    end

    sig { returns(T::Boolean) }
    def metadata_only?
      return true if Context.current.metadata_only?

      # These previews need the same livecheck blocks and platform variations as a real run.
      return false if %w[
        bump-cask-pr bump-formula-pr bump-unversioned-casks
        generate-formula-api generate-cask-api generate-internal-api
      ].include?(self.class.command_name)

      args.flags_only.include?("--dry-run") || PACKAGE_CODE_COMMANDS.exclude?(self.class.command_name)
    end

    # This method will be invoked when the command is run.
    #
    # @api public
    sig { abstract.void }
    def run; end
  end

  module Cmd
    # The command class for `brew` itself, allowing its args to be parsed.
    class Brew < AbstractCommand
      sig { override.void }
      def run; end
    end
  end
end
