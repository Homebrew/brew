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

      sig { returns(String) }
      def command_trimmed
        command.reject { |arg| arg.to_s.start_with?("--exclude") }
               .join(" ")
               .delete_prefix("#{HOMEBREW_LIBRARY}/Taps/")
               .delete_prefix("#{HOMEBREW_PREFIX}/")
               .delete_prefix("/usr/bin/")
      end

      sig { returns(String) }
      def command_short
        (@command - %W[
          brew
          -C
          #{HOMEBREW_PREFIX}
          #{HOMEBREW_REPOSITORY}
          #{@repository}
          #{Dir.pwd}
          --force
          --retry
          --verbose
          --json
        ].freeze).join(" ")
          .gsub(HOMEBREW_PREFIX.to_s, "")
          .gsub(HOMEBREW_REPOSITORY.to_s, "")
          .gsub(@repository.to_s, "")
          .gsub(Dir.pwd, "")
      end

      sig { returns(T::Boolean) }
      def passed?
        @status == :passed
      end

      sig { returns(T::Boolean) }
      def failed?
        @status == :failed
      end

      sig { returns(T::Boolean) }
      def ignored?
        @status == :ignored
      end

      sig { void }
      def puts_command
        puts Formatter.headline(command_trimmed, color: :blue)
      end

      sig { void }
      def puts_result
        puts Formatter.headline(Formatter.error("FAILED"), color: :red) unless passed?
      end

      sig { params(message: String, title: String, file: String, line: T.nilable(Integer)).void }
      def puts_github_actions_annotation(message, title, file, line)
        return unless GitHub::Actions.env_set?

        type = if passed?
          :notice
        elsif ignored?
          :warning
        else
          :error
        end

        annotation = GitHub::Actions::Annotation.new(type, message, title:, file:, line:)
        puts annotation
      end

      sig { params(title: String, _block: T.proc.void).void }
      def puts_in_github_actions_group(title, &_block)
        puts "::group::#{title}" if GitHub::Actions.env_set?
        yield
        puts "::endgroup::" if GitHub::Actions.env_set?
      end

      sig { returns(T::Boolean) }
      def output?
        @output.present?
      end

      # The execution time of the task.
      # Precondition: Step#run has been called.
      # @return execution time in seconds
      sig { returns(Float) }
      def time
        started_at = start_time
        finished_at = end_time
        raise "#{command_short} has not finished running" if started_at.nil? || finished_at.nil?

        finished_at - started_at
      end

      sig { void }
      def puts_full_output
        return if @output.blank? || @verbose

        puts_in_github_actions_group("Full #{command_short} output") do
          puts @output
        end
      end

      sig { params(name: String).returns([T.nilable(String), T.nilable(Integer)]) }
      def annotation_location(name)
        formula = Formulary.factory(name)
        method_sym = command.fetch(1).to_sym
        method_location = formula.method(method_sym).source_location if formula.respond_to?(method_sym)

        if method_location.present? && (method_location.first == formula.path.to_s)
          method_location
        else
          [formula.path.to_s, nil]
        end
      rescue FormulaUnavailableError
        glob_result = @repository.glob("**/#{name}*").first&.to_s if @repository
        [glob_result, nil]
      end

      sig { params(output: String, max_kb: Integer, context_lines: Integer).returns(String) }
      def truncate_output(output, max_kb:, context_lines:)
        output_lines = output.lines
        first_error_index = output_lines.find_index do |line|
          !line.strip.match?(/^::error( .*)?::/) &&
            (line.match?(/\berror:\s+/i) || line.match?(/\bcmake error\b/i))
        end

        if first_error_index.blank?
          output = []

          # Collect up to max_kb worth of the last lines of output.
          max_bytes = max_kb * 1024
          output_lines.reverse_each do |line|
            # Check output.present? so that we at least have _some_ output.
            break if line.bytesize + output.join.bytesize > max_bytes && output.present?

            output.unshift line
          end

          output.join
        else
          start = [first_error_index - context_lines, 0].max
          # Let GitHub Actions truncate us to 4KB if needed.
          output_lines.drop(start).join
        end
      end

      sig {
        params(dry_run: T::Boolean, fail_fast: T::Boolean, stdout_only: T::Boolean,
               block: T.nilable(T.proc.void)).void
      }
      def run(dry_run: false, fail_fast: false, stdout_only: false, &block)
        @start_time = T.let(Time.now, T.nilable(Time))

        puts_command
        if dry_run
          @end_time = @start_time
          @status = :passed
          puts_result
          return
        end

        validate_git_command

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
          success, output = run_command(stdout_only:)
        end

        @end_time = T.let(Time.now, T.nilable(Time))

        @status = step_status(success)

        puts_result

        # ActiveSupport can barf on some Unicode so don't use .present?
        if output.empty?
          puts if @verbose
        else
          normalise_output_encoding(output)
          @output = output
          return if passed?

          puts_full_output
          if GitHub::Actions.env_set?
            annotate_failures(@output)
          else
            puts
          end
        end

        exit 1 if fail_fast && failed?
      end

      private

      sig { void }
      def validate_git_command
        raise "git should always be called with -C!" if command[0] == "git" && %w[-C clone].exclude?(command[1])
      end

      sig { params(success: T::Boolean).returns(Symbol) }
      def step_status(success)
        return :passed if success

        @ignore_failures ? :ignored : :failed
      end

      sig { params(output: String).void }
      def normalise_output_encoding(output)
        output.force_encoding(Encoding::UTF_8)
        return if output.valid_encoding?

        output.encode!(Encoding::UTF_16, invalid: :replace)
        output.encode!(Encoding::UTF_8)
      end

      sig { params(stdout_only: T::Boolean).returns([T::Boolean, String]) }
      def run_command(stdout_only:)
        result = system_command command.fetch(0), args:         command.drop(1),
                                                  print_stdout: @verbose,
                                                  print_stderr: @verbose,
                                                  env:          @env
        success = result.success?
        return [true, result.stdout] if success && stdout_only

        [success, result.merged_output]
      end

      sig { params(output: String).void }
      def annotate_failures(output)
        @named_args.each do |name|
          next if name.blank?

          path, line = annotation_location(name)
          next if path.blank?

          # GitHub Actions has a 4KB maximum for annotations.
          annotation_output = truncate_output(output, max_kb: 4, context_lines: 5)

          annotation_title = "`#{command_trimmed}` failed on #{Homebrew::TestBot.runner_os_title_with_arch}!"
          file = path.delete_prefix("#{@repository}/")
          puts_in_github_actions_group("Truncated #{command_short} output") do
            puts_github_actions_annotation(annotation_output, annotation_title, file, line)
          end
        end
      end
    end
  end
end
