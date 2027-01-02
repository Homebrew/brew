# typed: strict
# frozen_string_literal: true

require "cask/artifact/abstract_artifact"
require "cask/artifact/bashcompletion"
require "cask/artifact/zshcompletion"
require "cask/artifact/fishcompletion"
require "cask/artifact/pwshcompletion"
require "extend/hash/keys"
require "utils/shell_completion"

module Cask
  module Artifact
    # Artifact corresponding to the `generate_completions_from_executable` stanza.
    class GeneratedCompletion < AbstractArtifact
      SUPPORTED_SHELLS = [:bash, :zsh, :fish, :pwsh].freeze

      sig { override.returns(Symbol) }
      def self.dsl_key
        :generate_completions_from_executable
      end

      sig {
        params(
          cask:                   Cask,
          args:                   T.any(Pathname, String),
          base_name:              T.nilable(String),
          shell_parameter_format: T.nilable(T.any(Symbol, String)),
          shells:                 T.nilable(T::Array[T.any(Symbol, String)]),
        ).returns(T.attached_class)
      }
      def self.from_args(cask, *args, base_name: nil, shell_parameter_format: nil, shells: nil)
        raise CaskInvalidError.new(cask.token, "'#{dsl_key}' requires at least one command") if args.empty?

        commands = args.to_a
        resolved_shells = (shells || ::Utils::ShellCompletion.default_completion_shells(shell_parameter_format))
                          .map(&:to_sym)

        unsupported_shells = resolved_shells - SUPPORTED_SHELLS
        unless unsupported_shells.empty?
          raise CaskInvalidError.new(
            cask.token,
            "'#{dsl_key}' does not support shell(s): #{unsupported_shells.join(", ")}",
          )
        end

        new(
          cask,
          commands,
          base_name:,
          shell_parameter_format:,
          shells:                 resolved_shells,
        )
      end

      sig {
        params(
          cask:                   Cask,
          commands:               T::Array[T.any(Pathname, String)],
          base_name:              T.nilable(String),
          shell_parameter_format: T.nilable(T.any(Symbol, String)),
          shells:                 T::Array[Symbol],
        ).void
      }
      def initialize(cask, commands, base_name:, shell_parameter_format:, shells:)
        @resolved_base_name = T.let(nil, T.nilable(String))

        super(cask, *commands, base_name:, shell_parameter_format:, shells:)

        @commands = commands
        @base_name = base_name
        @shell_parameter_format = shell_parameter_format
        @shells = shells
        @resolved_base_name = T.let(nil, T.nilable(String))
        @reported_paths = T.let([], T::Array[Pathname])
      end

      sig { returns(T::Array[T.any(Pathname, String)]) }
      attr_reader :commands

      sig { returns(T.nilable(String)) }
      attr_reader :base_name

      sig { returns(T.nilable(T.any(Symbol, String))) }
      attr_reader :shell_parameter_format

      sig { returns(T::Array[Symbol]) }
      attr_reader :shells

      sig { override.returns(String) }
      def summarize
        "#{commands.join(" ")} (base_name: #{resolved_base_name}, shells: #{shells.join(", ")})"
      end

      sig {
        params(
          adopt:        T::Boolean,
          auto_updates: T.nilable(T::Boolean),
          force:        T::Boolean,
          verbose:      T::Boolean,
          predecessor:  T.nilable(Cask),
          command:      T.class_of(SystemCommand),
        ).void
      }
      def install_phase(adopt: false, auto_updates: false, force: false, verbose: false, predecessor: nil,
                        command: SystemCommand)
        executable = staged_path_join_executable(commands.fetch(0))
        completion_commands = [executable, *commands[1..]]
        # Rolling back a failed upgrade reinstalls a version whose completions are already staged.
        missing_shells = shells.reject { |shell| completion_artifact(shell).source.file? }
        completions = missing_shells.map do |shell|
          popen_read_env = { "SHELL" => shell.to_s }
          {
            "shell"           => shell.to_s,
            "commands"        => completion_commands.map(&:to_s),
            "shell_parameter" => ::Utils::ShellCompletion.completion_shell_parameter(
              shell_parameter_format, shell, executable.to_s, popen_read_env
            ),
            "env"             => popen_read_env,
            "output_path"     => completion_artifact(shell).source.to_s,
            "print_stderr"    => false,
          }
        end

        if completions.any? && (sandbox = cask_sandbox)
          begin
            missing_shells.each do |shell|
              source = completion_artifact(shell).source
              refuse_symlinks(source)
              source.dirname.mkpath
              sandbox.allow_write_path source.dirname
            end
            run_cask_sandbox(sandbox, { "action" => "generated_completions", "completions" => completions })
          rescue => e
            opoo "Failed to generate completions for #{cask}: #{e}"
          end
        else
          completions.each { |completion| write_completion(completion, executable) }
        end

        @reported_paths = []
        shells.each do |shell|
          artifact = completion_artifact(shell)
          next unless artifact.source.file?

          refuse_symlinks(artifact.source)
          if unowned_file?(artifact)
            @reported_paths << artifact.target
            next
          end

          artifact.install_phase(adopt:, force:, verbose:, command:)
        rescue => e
          opoo "Failed to link #{shell} generated completions: #{e}"
        end
        return if @reported_paths.empty?

        opoo <<~EOS
          Some completions for #{cask} were not linked because these paths are in use:
            #{@reported_paths.join("\n  ")}
          Older versions of Homebrew wrote generated completions directly to these paths.
          Homebrew cannot tell whether you created or changed them, so it left them in place.
          If you do not need them, delete them and run:
            brew reinstall --cask #{cask.full_name}
        EOS
      end

      sig {
        params(
          skip:      T::Boolean,
          force:     T::Boolean,
          verbose:   T::Boolean,
          successor: T.nilable(Cask),
          upgrade:   T::Boolean,
          reinstall: T::Boolean,
          command:   T.class_of(SystemCommand),
        ).void
      }
      def uninstall_phase(skip: false, force: false, verbose: false, successor: nil, upgrade: false,
                          reinstall: false, command: SystemCommand)
        retained_paths = []
        shells.each do |shell|
          artifact = completion_artifact(shell)
          retained_paths << artifact.target if unowned_file?(artifact)
          next unless artifact.target_links_to_source?

          refuse_symlinks(artifact.source)
          artifact.uninstall_phase(command:)
        rescue => e
          opoo "Failed to remove #{shell} generated completions: #{e}"
        end

        # An upgrade, a reinstall and the cleanup of a failed installation already warn in `install_phase`.
        retained_paths -= @reported_paths
        return if upgrade || reinstall || retained_paths.empty?

        opoo <<~EOS
          Some completion files for #{cask} were not removed:
            #{retained_paths.join("\n  ")}
          Older versions of Homebrew wrote generated completions directly to these paths.
          Homebrew cannot tell whether you created or changed them, so it left them in place.
          Review them before deleting them manually.
        EOS
      end

      private

      sig { params(completion: T::Hash[String, T.untyped], executable: Pathname).void }
      def write_completion(completion, executable)
        output_path = Pathname(completion.fetch("output_path"))
        refuse_symlinks(output_path)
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

      # An archive can ship these paths as symlinks, which could lead to files outside the cask.
      sig { params(path: Pathname).void }
      def refuse_symlinks(path)
        symlink = path.ascend.take_while { |parent| parent != cask.staged_path }.find(&:symlink?)
        raise CaskError, "refusing to follow symlink #{symlink}" if symlink
      end

      # Older versions wrote plain files to the completion directories, so nothing shows whether one is
      # theirs or the user's. A symlink shows what it belongs to.
      sig { params(artifact: ShellCompletion).returns(T::Boolean) }
      def unowned_file?(artifact)
        artifact.target.file? && !artifact.target.symlink?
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

      sig { params(shell: Symbol).returns(ShellCompletion) }
      def completion_artifact(shell)
        source = cask.staged_path/".homebrew-completions"/shell.to_s/resolved_base_name
        case shell
        when :bash
          BashCompletion.new(cask, source, target: resolved_base_name)
        when :zsh
          ZshCompletion.new(cask, source, target: resolved_base_name)
        when :fish
          FishCompletion.new(cask, source, target: resolved_base_name)
        when :pwsh
          PwshCompletion.new(cask, source, target: resolved_base_name)
        else
          raise ArgumentError, "unsupported shell: #{shell}"
        end
      end
    end
  end
end
