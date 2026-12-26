# typed: strict
# frozen_string_literal: true

module Cask
  module Artifact
    class GeneratedCompletion
      private

      sig { params(completion: T::Hash[String, T.untyped], executable: Pathname).void }
      def write_completion(completion, executable)
        output_path = Pathname(completion.fetch("output_path"))
        output_path.dirname.mkpath
        output_path.write(
          ::Utils::ShellCompletion.generate_completion_output(
            completion.fetch("commands"),
            completion["shell_parameter"],
            completion.fetch("env"),
            print_stderr: completion.fetch("print_stderr"),
          ),
        )
      rescue => e
        opoo "Failed to generate #{completion.fetch("shell")} completions from #{executable}: #{e}"
      end

      sig { returns(String) }
      def resolved_base_name
        @resolved_base_name ||= begin
          executable = staged_path_join_executable(commands.fetch(0))
          name = base_name || File.basename(executable.to_s)
          name = cask.token if name.empty?
          name
        end
        @resolved_base_name
      end

      sig { params(shell: Symbol).returns(Pathname) }
      def completion_script_path(shell)
        case shell
        when :bash
          BashCompletion.new(cask, resolved_base_name).resolve_target(resolved_base_name)
        when :zsh
          ZshCompletion.new(cask, resolved_base_name).resolve_target(resolved_base_name)
        when :fish
          FishCompletion.new(cask, resolved_base_name).resolve_target(resolved_base_name)
        when :pwsh
          PwshCompletion.new(cask, resolved_base_name).resolve_target(resolved_base_name)
        else
          raise ArgumentError, "unsupported shell: #{shell}"
        end
      end
    end
  end
end
