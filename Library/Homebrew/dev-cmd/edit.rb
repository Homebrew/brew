# typed: strict
# frozen_string_literal: true

require "utils/editor"

require "abstract_command"
require "formula"

module Homebrew
  module DevCmd
    class Edit < AbstractCommand
      cmd_args do
        description <<~EOS
          Open a <formula>, <cask> or <tap> in the editor set by `$EDITOR` or `$HOMEBREW_EDITOR`,
          or open the Homebrew repository for editing if no argument is provided.
        EOS
        switch "--formula", "--formulae",
               description: "Treat all named arguments as formulae."
        switch "--cask", "--casks",
               description: "Treat all named arguments as casks."
        switch "--print-path",
               description: "Print the file path to be edited, without opening an editor."

        conflicts "--formula", "--cask"

        named_args [:formula, :cask, :tap], without_api: true
      end

      sig { override.void }
      def run
        restore_editor_environment!

        check_repository!

        paths = if args.named.empty?
          project_paths
        else
          install_missing_taps
          args.named.to_paths.each { |path| report_missing_path(path) unless path.exist? }
        end

        if args.print_path?
          paths.each { puts it }
          return
        end

        Utils::Editor.open(*paths)

        is_formula = T.let(false, T::Boolean)
        if !Homebrew::EnvConfig.no_env_hints? && paths.any? do |path|
             next unless path.is_a?(Pathname)

             is_formula = core_formula_path?(path)
             is_formula || core_cask_path?(path) || path == CoreTap.instance.path || core_cask_tap?(path)
           end
          from_source = " --build-from-source" if is_formula
          no_api = "HOMEBREW_NO_INSTALL_FROM_API=1 " unless Homebrew::EnvConfig.no_install_from_api?
          puts <<~EOS
            To test your local edits, run:
              #{no_api}brew install#{from_source} --verbose --debug #{args.named.join(" ")}
          EOS
        end
      end

      private

      sig { returns(T::Array[T.any(String, Pathname)]) }
      def project_paths
        # Sublime requires opting into the project editing path,
        # as opposed to VS Code which will infer from the .vscode path
        if Utils::Editor.command(silent: true) == "subl"
          ["--project", HOMEBREW_REPOSITORY/".sublime/homebrew.sublime-project"]
        else
          # If no formulae are listed, open the project root in an editor.
          [HOMEBREW_REPOSITORY]
        end
      end

      sig { void }
      def check_repository!
        return if (HOMEBREW_REPOSITORY/".git").exist?

        odie <<~EOS
          Homebrew's Git repository has not been set up.
          The first `brew update` discards local changes, so run it before `brew edit`.
        EOS
      end

      sig { params(path: Pathname).void }
      def report_missing_path(path)
        name = path.basename(".rb").to_s

        if Regexp.new("#{HOMEBREW_TAP_DIR_REGEX.source}$").match?(path.to_s)
          raise TapUnavailableError, Tap.from_path(path)&.name || path.to_s
        end

        if args.cask? || core_cask_path?(path)
          if !CoreCaskTap.instance.installed? && Homebrew::API.cask_token?(name)
            command = "brew tap --force #{CoreCaskTap.instance.name}"
            action = "tap #{CoreCaskTap.instance.name}"
          else
            command = "brew create --cask --set-name #{name} $URL"
            action = "create a new cask"
          end
        elsif core_formula_path?(path) &&
              !CoreTap.instance.installed? &&
              Homebrew::API.formula_name?(name)
          command = "brew tap --force #{CoreTap.instance.name}"
          action = "tap #{CoreTap.instance.name}"
        else
          command = "brew create --set-name #{name} $URL"
          action = "create a new formula"
        end

        raise UsageError, <<~EOS
          #{name} doesn't exist on disk.
          Run #{Formatter.identifier(command)} to #{action}!
        EOS
      end

      sig { void }
      def restore_editor_environment!
        ENV["COLORTERM"] = ENV.fetch("HOMEBREW_COLORTERM", nil)
        # Recover $TMPDIR for emacsclient
        ENV["TMPDIR"] = ENV.fetch("HOMEBREW_TMPDIR", nil)

        # VS Code remote development relies on this env var to work
        return if Utils::Editor.command(silent: true) != "code"
        return unless ENV.include?("HOMEBREW_VSCODE_IPC_HOOK_CLI")

        ENV["VSCODE_IPC_HOOK_CLI"] = ENV.fetch("HOMEBREW_VSCODE_IPC_HOOK_CLI", nil)
      end

      sig { params(path: Pathname).returns(T::Boolean) }
      def core_formula_path?(path)
        path.fnmatch?("**/homebrew-core/Formula/**.rb", File::FNM_DOTMATCH)
      end

      sig { params(path: Pathname).returns(T::Boolean) }
      def core_cask_path?(path)
        path.fnmatch?("**/homebrew-cask/Casks/**.rb", File::FNM_DOTMATCH)
      end

      sig { params(path: Pathname).returns(T::Boolean) }
      def core_cask_tap?(path)
        path == CoreCaskTap.instance.path
      end

      sig { void }
      def install_missing_taps
        core = CoreTap.instance
        cask = CoreCaskTap.instance
        args.named.each do |name|
          if !args.cask? && !core.installed? &&
             Homebrew::API.formula_name?(name.delete_prefix("#{core.name}/"))
            core.install(force: true)
          elsif !args.formula? && !cask.installed? &&
                Homebrew::API.cask_token?(name.delete_prefix("#{cask.name}/"))
            cask.install(force: true)
          end
        end
      end
    end
  end
end
