# typed: strict
# frozen_string_literal: true

class FormulaVersions
  # Full history includes earlier lifetimes of a deleted and re-added path.
  # Vulns::History skips proven absent paths, which are not formula builds.
  sig {
    params(branch: String, all_history: T::Boolean, _block: T.proc.params(revision: String, path: String).void).void
  }
  def rev_list(branch, all_history: false, &_block)
    repository.cd do
      rev_list_cmd = ["git", "rev-list", "--abbrev-commit"]
      rev_list_cmd << "--remove-empty" unless all_history
      [relative_path, old_relative_path].compact.each do |entry|
        Utils.popen_read(*rev_list_cmd, branch, "--", entry, safe: all_history)
             .each_line(chomp: true) { |revision| yield revision, entry }
      end
    end
  end

  sig {
    type_parameters(:U)
      .params(
        revision:              String,
        formula_relative_path: String,
        source:                T.nilable(String),
        _block:                T.proc.params(arg0: Formula).returns(T.type_parameter(:U)),
      ).returns(T.nilable(T.type_parameter(:U)))
  }
  def formula_at_revision(revision, formula_relative_path = relative_path, source: nil, &_block)
    @load_error = nil
    Homebrew.raise_deprecation_exceptions = true
    LegacyMacOS.simulated_target = @simulated_target

    # rev_list visits the current path first. At a sharding rename, the old
    # path is absent in the same commit; reuse the already-loaded new path.
    formula = @formula_at_revision[revision] || begin
      nostdout do
        Formulary.from_contents(
          name,
          path,
          (source || file_contents_at_revision(revision, formula_relative_path))
            .sub(/\A(?:(?:[ \t]*#[^\n]*\n|[ \t]*\n)|(?:=begin[^\n]*(?:\n|\z).*?^=end[^\n]*(?:\n|\z)))*/m) do |header|
              "#{header}Formula = ScriptFileFormula = ::FormulaVersions.legacy_formula_class;"
            end,
          ignore_errors: true,
        )
      end
    rescue FormulaUnavailableError => e
      @load_error = e.cause || e
      nil
    rescue Homebrew::UntrustedTapError, MacOSVersion::Error
      raise
    rescue StandardError, ScriptError => e
      @load_error = e
      raise if Homebrew::EnvConfig.disable_load_formula?

      require "utils/backtrace"

      # We rescue these so that we can skip bad versions and
      # continue walking the history
      odebug "#{e} in #{name} at revision #{revision}", Utils::Backtrace.clean(e)
      nil
    end

    return if formula.nil?

    @formula_at_revision[revision] = formula
    yield formula
  ensure
    Homebrew.raise_deprecation_exceptions = false
    LegacyMacOS.simulated_target = false
  end

  # Only a successful tree lookup proves absence; a failed Git command must
  # not turn unreadable history into a skipped revision.
  sig { params(revision: String, relative_path: String).returns(T::Boolean) }
  def path_absent_at_revision?(revision, relative_path)
    repository.cd do
      Utils.popen_read("git", "ls-tree", "--full-tree", "--name-only", "-z",
                       revision, "--", relative_path, safe: true).empty?
    end
  end

  private

  sig { params(revision: String, relative_path: String).returns(String) }
  def file_contents_at_revision(revision, relative_path)
    repository.cd { Utils.popen_read("git", "cat-file", "blob", "#{revision}:#{relative_path}") }
  end

  sig {
    type_parameters(:U)
      .params(block: T.proc.returns(T.type_parameter(:U)))
      .returns(T.type_parameter(:U))
  }
  def nostdout(&block)
    if verbose?
      yield
    else
      Utils::Output.redirect_stdout(File::NULL, &block)
    end
  end
end
