# typed: strict
# frozen_string_literal: true

module Homebrew
  module Style
    sig {
      params(
        files:       T::Array[Pathname],
        output_type: Symbol,
        fix:         T::Boolean,
        todo:        T::Boolean,
        except_cops: T.nilable(T::Array[String]),
        only_cops:   T.nilable(T::Array[String]),
        reset_cache: T::Boolean,
        debug:       T::Boolean,
        verbose:     T::Boolean,
      ).returns(T.any(Offenses, T::Boolean))
    }
    def self.check_style_impl(files, output_type, fix: false, todo: false, except_cops: nil, only_cops: nil,
                              reset_cache: false, debug: false, verbose: false)
      raise ArgumentError, "Invalid output type: #{output_type.inspect}" if [:print, :json].exclude?(output_type)

      ruby_files, shell_files, actionlint_files = style_files(files)
      rubocop_needed = files.blank? || ruby_files.any?
      shell_needed = files.blank? || shell_files.any?

      actionlint_files = github_workflow_files if files.blank? && actionlint_files.blank?
      actionlint_needed = actionlint_required?(actionlint_files, all: files.blank?)

      shellcheck_path, shfmt_path, actionlint_path = resolve_shell_tools(shell_needed:, actionlint_needed:)

      shellcheck_out = StringIO.new
      shellcheck_err = StringIO.new
      shfmt_out = StringIO.new
      shfmt_err = StringIO.new
      actionlint_out = StringIO.new
      actionlint_err = StringIO.new

      skipped_result = if output_type == :json
        []
      else
        true
      end

      # Run the shell and GitHub Actions checks on background threads with
      # buffered output while RuboCop runs on the main thread.
      shell_thread = Thread.new do
        next [skipped_result, true] unless shell_needed

        shellcheck_result = run_shellcheck(shell_files, output_type, fix:, shellcheck_path:,
                                           out: shellcheck_out, err: shellcheck_err)
        # `shellcheck --fix` and `shfmt --write` may touch the same files so
        # they must not run concurrently with each other.
        shfmt_result = run_shfmt!(shell_files, fix:, shfmt_path:,
                                  out: shfmt_out, err: shfmt_err)
        [shellcheck_result, shfmt_result]
      end
      actionlint_thread = Thread.new do
        !actionlint_needed ||
          run_actionlint!(actionlint_files, actionlint_path:, shellcheck_path:,
                          out: actionlint_out, err: actionlint_err)
      end

      rubocop_result = if rubocop_needed
        run_rubocop(ruby_files, output_type, fix:, todo:, except_cops:, only_cops:, reset_cache:, debug:, verbose:)
      else
        skipped_result
      end

      shellcheck_result, shfmt_result = shell_thread.value
      actionlint_result = actionlint_thread.value

      [
        [shellcheck_out, shellcheck_err],
        [shfmt_out, shfmt_err],
        [actionlint_out, actionlint_err],
      ].each do |out, err|
        $stdout.print out.string
        $stderr.print err.string
      end

      if output_type == :json
        Offenses.new(
          T.cast(rubocop_result, T::Array[T::Hash[String, T.untyped]]) +
          T.cast(shellcheck_result, T::Array[T::Hash[String, T.untyped]]),
        )
      else
        [rubocop_result, shellcheck_result, shfmt_result, actionlint_result].all?
      end
    end

    sig {
      params(shell_needed: T::Boolean, actionlint_needed: T::Boolean)
        .returns([T.nilable(Pathname), T.nilable(Pathname), T.nilable(Pathname)])
    }
    private_class_method def self.resolve_shell_tools(shell_needed:, actionlint_needed:)
      # Resolve the linter executables (installing them if necessary) before
      # spawning threads so those threads cannot race to install formulae.
      shellcheck_path = (shellcheck if shell_needed || actionlint_needed)
      shfmt_path = (shfmt if shell_needed)
      actionlint_path = (actionlint if actionlint_needed)
      [shellcheck_path, shfmt_path, actionlint_path]
    end

    sig { params(actionlint_files: T::Array[Pathname], all: T::Boolean).returns(T::Boolean) }
    def self.actionlint_required?(actionlint_files, all:)
      has_actionlint_workflow = actionlint_files.any? do |path|
        path.to_s.end_with?("/.github/workflows/actionlint.yml")
      end
      odebug "actionlint workflow detected. Skipping actionlint checks." if has_actionlint_workflow
      all || (!has_actionlint_workflow && actionlint_files.any?)
    end
    private_class_method :actionlint_required?

    sig { params(files: T::Array[Pathname]).returns([T::Array[Pathname], T::Array[Pathname], T::Array[Pathname]]) }
    def self.style_files(files)
      ruby_files = T.let([], T::Array[Pathname])
      shell_files = T.let([], T::Array[Pathname])
      actionlint_files = T.let([], T::Array[Pathname])
      Array(files).map { Pathname(it) }.each do |path|
        # Check an explicitly named formula alias at its target under the installed tap.
        if (tap = Tap.from_path(path)) && path.dirname.expand_path == tap.alias_dir && path.symlink? && path.file?
          target = path.realpath.relative_path_from(tap.path.realpath)
          path = tap.path/target if target.each_filename.first != ".."
        end

        case path.extname
        when ".rb"
          ruby_files << path
        when ".sh"
          shell_files << path
        when ".yml"
          actionlint_files << path if path.realpath.to_s.include?("/.github/workflows/")
        else
          if shell_scripts.include?(path)
            shell_files << path
            next
          end

          ruby_files << path
          shell_files += if [HOMEBREW_PREFIX, HOMEBREW_REPOSITORY].include?(path)
            shell_scripts
          else
            path.glob("**/*.sh")
                .reject { |file_path| file_path.to_s.include?("/vendor/") || file_path.directory? }
          end
          actionlint_files += (path/".github/workflows").glob("*.y{,a}ml")
        end
      end

      [ruby_files, shell_files, actionlint_files]
    end
    private_class_method :style_files
  end
end
