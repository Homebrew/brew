# typed: strict
# frozen_string_literal: true

module Homebrew
  module Style
    # In CI `brew style` takes ~70s on Homebrew/brew and ~140s on the official
    # taps, nearly all of it RuboCop; each of these linters needs a few seconds.
    SHELLCHECK_TIMEOUT = 60
    SHFMT_TIMEOUT = 60
    ACTIONLINT_TIMEOUT = 30

    sig {
      params(
        executable: T.any(String, Pathname),
        args:       T::Array[T.any(String, Pathname)],
        files:      T::Array[Pathname],
        timeout:    Integer,
      ).returns(SystemCommand::Result)
    }
    private_class_method def self.run_linter(executable, args, files, timeout:)
      system_command executable, args: [*args, *files], print_stderr: false, timeout:
    rescue Timeout::Error
      raise Timeout::Error, "#{File.basename(executable)} did not finish within #{timeout}s on " \
                            "#{files.length} file(s)."
    end

    sig {
      params(
        files:           T::Array[Pathname],
        actionlint_path: T.nilable(Pathname),
        shellcheck_path: T.nilable(Pathname),
        out:             T.any(IO, StringIO),
        err:             T.any(IO, StringIO),
      ).returns(T::Boolean)
    }
    def self.run_actionlint!(files, actionlint_path: nil, shellcheck_path: nil, out: $stdout, err: $stderr)
      actionlint_path ||= actionlint
      shellcheck_path ||= shellcheck
      files = github_workflow_files if files.blank?

      tap_configs = files.filter_map do |f|
        tap = Tap.from_path(f)
        next unless tap

        tap_config = tap.path/".github/actionlint.yaml"
        tap_config if tap_config.exist?
      end.uniq

      config_file = if tap_configs.one?
        tap_configs.fetch(0)
      else
        HOMEBREW_REPOSITORY/".github/actionlint.yaml"
      end

      # the ignore is to avoid false positives in e.g. actions, homebrew-test-bot
      args = ["-shellcheck", shellcheck_path,
              "-config-file", config_file,
              "-ignore", "image: string; options: string",
              "-ignore", "label .* is unknown"]
      args << "-color" if Tty.color?
      result = run_linter(actionlint_path, args, files, timeout: ACTIONLINT_TIMEOUT)
      out.print result.stdout
      err.print result.stderr
      result.success?
    end

    sig { returns(T::Array[Pathname]) }
    def self.github_workflow_files
      HOMEBREW_REPOSITORY.glob(".github/workflows/*.yml")
    end

    sig { returns(Pathname) }
    def self.actionlint
      require "formula"
      executable = Formula["actionlint"].ensure_installed!(latest:       true,
                                                           reason:       "GitHub Actions checks",
                                                           executable:   "actionlint",
                                                           version_args: ["-version"])
      T.cast(executable, Pathname)
    end
  end
end
