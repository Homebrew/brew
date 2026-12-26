# typed: strict
# frozen_string_literal: true

module Homebrew
  module InstallSteps
    class Runner
      private

      sig { params(step: Step).void }
      def run_serialised_command(step)
        command = resolve_command(step_path(step, "command"))
        args = T.cast(step["args"], T.nilable(T::Array[String]))&.map { |arg| expand_template_tokens(arg) } || []
        env = step["env"] || {}
        environment = T.cast(env, PathSpec)
                       .transform_values { |value| expand_template_tokens(value.to_s) }
        input = if step.key?("stdin_path")
          resolve_step_path(step, "stdin_path").read
        else
          []
        end
        working_directory = resolve_step_path(step, "chdir") if step.key?("chdir")
        result = @command.run(command, args:, sudo: step["sudo"] == true, env: environment, input:,
                                     must_succeed: step["allow_failure"] != true,
                                     print_stdout: step["print_stdout"] == true,
                                     print_stderr: step["suppress_stderr"] != true,
                                     chdir: working_directory)

        return unless step.key?("stdout_path")
        return unless result.success?

        output_path = resolve_step_path(step, "stdout_path")
        output_path.dirname.mkpath
        output_path.write(result.stdout)
      end

      sig { params(step: Step).void }
      def run_terminate_process(step)
        T.cast(step["notices"], T.nilable(T::Array[String]))&.each do |notice|
          ohai expand_template_tokens(notice)
        end
        name = expand_template_tokens(step_string(step, "name"))
        if step["match"] == "full"
          command = "/usr/bin/pkill"
          args = ["-f", name]
        else
          command = "/usr/bin/killall"
          args = [name]
        end
        attempts = step["attempts"] || 1
        attempts = T.cast(attempts, Integer)

        begin
          run_command command, *args, sudo: step["sudo"] == true
        rescue ErrorDuringExecution
          attempts -= 1
          if attempts <= 0
            failure_message = T.cast(step["failure_message"], T.nilable(String))
            opoo expand_template_tokens(failure_message) if failure_message
            raise if step["must_succeed"] == true

            return
          end

          sleep 1
          retry
        end
      end

      sig { params(step: Step).void }
      def run_uninstall_step(step)
        return if step.fetch("type") != "symlink"
        return if step["uninstall"] != true

        target = resolve_step_path(step, "target")
        return unless target.symlink?
        return if read_symlink(target, step) != Pathname(link_source(step_path(step, "source")))

        if step["sudo"] == true || (step["sudo"] == "if_needed" && !target.dirname.writable?)
          require "cask/utils"
          ::Cask::Utils.gain_permissions_remove(target, command: @command)
        else
          FileUtils.rm_f target
        end
      end

      sig { params(spec: PathSpec).returns(SystemCommandArg) }
      def resolve_command(spec)
        return expand_template_tokens(spec.fetch("path")) if spec["base"].blank? || spec["base"] == "relative"

        resolve_path(spec)
      end

      sig { params(formula: String, executable: String, args: SystemCommandArg).void }
      def run_formula_tool(formula, executable, *args)
        require "utils/path"

        tool = Utils::Path.formula_opt_bin(formula)/executable
        raise ArgumentError, "#{formula} is missing required executable: #{tool}" unless tool.executable?

        run_command tool, *args
      end

      sig { params(command: SystemCommandArg, args: SystemCommandArg, sudo: T::Boolean).void }
      def run_command(command, *args, sudo: false)
        @command.run!(command, args: args, sudo:, print_stdout: true, print_stderr: true)
      end

      sig { params(command: SystemCommandArg, args: SystemCommandArg, sudo: T::Boolean).returns(String) }
      def run_command_output(command, *args, sudo: false)
        @command.run!(command, args: args, sudo:, print_stderr: true).stdout
      end
    end
  end
end
