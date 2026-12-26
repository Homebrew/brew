# typed: strict
# frozen_string_literal: true

require "system_command"
require "utils/github/actions"

module Homebrew
  module TestBot
    sig { returns(String) }
    def self.runner_os_title
      raise NotImplementedError, "Homebrew::TestBot.runner_os_title must be implemented in extend/os."
    end

    sig { returns(String) }
    def self.runner_os_title_with_arch
      runner_os_title
    end

    # Wraps command invocations. Instantiated by Test#test.
    # Handles logging and pretty-printing.
    class Step
      include SystemCommand::Mixin

      sig { returns(T::Array[String]) }
      attr_reader :command

      sig { returns(T.nilable(String)) }
      attr_reader :name

      sig { returns(Symbol) }
      attr_reader :status

      sig { returns(T.nilable(String)) }
      attr_reader :output

      sig { returns(T.nilable(Time)) }
      attr_reader :start_time, :end_time

      # Instantiates a Step object.
      # @param command Command to execute and arguments.
      # @param env Environment variables to set when running command.
      sig {
        params(
          command:         T::Array[String],
          env:             T::Hash[String, T.nilable(T.any(String, T::Boolean, PATH))],
          verbose:         T::Boolean,
          named_args:      T.nilable(T.any(String, T::Array[String])),
          ignore_failures: T::Boolean,
          repository:      T.nilable(Pathname),
        ).void
      }
      def initialize(command, env:, verbose:, named_args: nil, ignore_failures: false, repository: nil)
        names = [named_args].flatten.compact.map(&:to_s)
        @named_args = T.let(names, T::Array[String])
        resolved_command = command + @named_args
        @command = T.let(resolved_command, T::Array[String])
        @env = env
        @verbose = verbose
        @ignore_failures = ignore_failures
        @repository = repository

        command_name = command[1]&.delete("-")
        @name = T.let(command_name, T.nilable(String))
        @status = T.let(:running, Symbol)
        @output = T.let(nil, T.nilable(String))
      end

      sig { params(dry_run: T::Boolean, fail_fast: T::Boolean, block: T.nilable(T.proc.void)).void }
      def run(dry_run: false, fail_fast: false, &block)
        @start_time = T.let(Time.now, T.nilable(Time))

        puts_command
        if dry_run
          @end_time = @start_time
          @status = :passed
          puts_result
          return
        end

        raise "git should always be called with -C!" if command[0] == "git" && %w[-C clone].exclude?(command[1])

        if block
          begin
            yield
            success = true
            output = ""
          rescue SystemExit, StandardError => e
            success = e.is_a?(SystemExit) && e.success?
            output = e.to_s.dup
            puts output if @verbose
          end
        else
          result = system_command command.fetch(0), args:         command.drop(1),
                                                    print_stdout: @verbose,
                                                    print_stderr: @verbose,
                                                    env:          @env
          success = result.success?
          output = result.merged_output
        end

        @end_time = T.let(Time.now, T.nilable(Time))

        @status = if success
          :passed
        elsif @ignore_failures
          :ignored
        else
          :failed
        end

        puts_result

        # ActiveSupport can barf on some Unicode so don't use .present?
        if output.empty?
          puts if @verbose
          exit 1 if fail_fast && failed?
          return
        end

        output.force_encoding(Encoding::UTF_8)
        @output = if output.valid_encoding?
          output
        else
          output.encode!(Encoding::UTF_16, invalid: :replace)
          output.encode!(Encoding::UTF_8)
        end

        return if passed?

        puts_full_output

        unless GitHub::Actions.env_set?
          puts
          exit 1 if fail_fast && failed?
          return
        end

        @named_args.each do |name|
          next if name.blank?

          path, line = annotation_location(name)
          next if path.blank?

          # GitHub Actions has a 4KB maximum for annotations.
          annotation_output = truncate_output(@output, max_kb: 4, context_lines: 5)

          annotation_title = "`#{command_trimmed}` failed on #{Homebrew::TestBot.runner_os_title_with_arch}!"
          file = path.delete_prefix("#{@repository}/")
          puts_in_github_actions_group("Truncated #{command_short} output") do
            puts_github_actions_annotation(annotation_output, annotation_title, file, line)
          end
        end

        exit 1 if fail_fast && failed?
      end
    end

    require_relative "step/output"
    require_relative "step/annotations"
  end
end
