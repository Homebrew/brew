# typed: strict
# frozen_string_literal: true

require "api/env"
require "utils/profiling"

require "utils/text"

require "abstract_command"
require "formula"
require "utils/curl"
require "utils/github/actions"
require "utils/spdx"
require "extend/ENV"
require "formula_cellar_checks"
require "cmd/search"
require "style"
require "date"
require "missing_formula"
require "digest"
require "json"
require "formula_auditor"
require "tap_auditor"
require "utils/git"

module Homebrew
  module DevCmd
    class Audit < AbstractCommand
      cmd_args do
        description <<~EOS
          Check <formula> or <cask> for Homebrew coding style violations. This should be run
          before submitting a new formula or cask. If no <formula> or <cask> are provided, check
          all locally available formulae and casks and skip style checks. Will exit with a
          non-zero status if any errors are found.
        EOS
        flag   "--os=", description: "Audit the given operating system. (Pass `all` to audit all operating systems.)"
        flag   "--arch=", description: "Audit the given CPU architecture. (Pass `all` to audit all architectures.)"
        switch "--strict", description: "Run additional, stricter style checks."
        switch "--git", description: "Run additional, slower style checks that navigate the Git repository."
        switch "--online", description: "Run additional, slower style checks that require a network connection."
        switch "--installed", description: "Only check formulae and casks that are currently installed."
        switch "--eval-all",
               description: "Evaluate all available formulae and casks, whether installed or not, to audit them.",
               env:         :eval_all,
               replacement: "the default trusted-tap behaviour",
               odisabled:   true
        switch "--new",
               description: "Run various additional style checks to determine if a new formula or cask is eligible " \
                            "for Homebrew. This should be used when creating new formulae or casks and implies " \
                            "`--strict` and `--online`."
        switch "--[no-]signing",
               description: "Audit for app signatures, which are required by macOS on ARM.",
               odisabled:   true
        switch "--changed", description: "Check files that were changed from the `main` branch."
        flag   "--tap=", description: "Check formulae and casks within the given tap, specified as <user>`/`<repo>."
        switch "--fix",
               description: "Fix style violations automatically using RuboCop's auto-correct feature. " \
                            "When passed with `--online` for casks, also correct the `depends_on macos:` " \
                            "stanza and the case of artifact stanzas."
        # odeprecated: remove in a future release.
        switch "--display-cop-names",
               description: "Include the RuboCop cop name for each violation in the output. This is the default.",
               hidden:      true
        switch "--display-filename",
               description: "Prefix every line of output with the file or formula name being audited, to " \
                            "make output easy to grep."
        switch "--skip-style",
               description: "Skip running non-RuboCop style checks. Useful if you plan on running " \
                            "`brew style` separately. Enabled by default unless a formula is specified by name."
        switch "-D", "--audit-debug", description: "Enable debugging and profiling of audit methods."
        comma_array "--only",
                    description: "Specify a comma-separated <method> list to only run the methods named " \
                                 "`audit_`<method>."
        comma_array "--except",
                    description: "Specify a comma-separated <method> list to skip running the methods named " \
                                 "`audit_`<method>."
        comma_array "--only-cops",
                    description: "Specify a comma-separated <cops> list to check for violations of only the listed " \
                                 "RuboCop cops."
        comma_array "--except-cops",
                    description: "Specify a comma-separated <cops> list to skip checking for violations of the " \
                                 "listed RuboCop cops."
        switch "--formula", "--formulae", description: "Treat all named arguments as formulae."
        switch "--cask", "--casks", description: "Treat all named arguments as casks."

        conflicts "--installed", "--eval-all", "--changed", "--tap"
        conflicts "--only", "--except"
        conflicts "--only-cops", "--except-cops", "--strict"
        conflicts "--only-cops", "--except-cops", "--only"
        conflicts "--formula", "--cask"

        named_args [:formula, :cask], without_api: true
      end

      sig { params(total: Integer, corrected: Integer, sources: T::Hash[Symbol, Integer]).returns(String) }
      def format_problem_summary(total, corrected, sources)
        errors_summary = Utils.pluralize("problem", total, include_count: true)

        error_sources = sources.filter_map do |type, count|
          Utils.pluralize(type.to_s, count, include_count: true) unless count.zero?
        end

        errors_summary += " in #{Utils::Text.to_sentence(error_sources)}" if error_sources.any?

        errors_summary += " detected"

        return errors_summary unless corrected.positive?

        corrected_problems = Utils.pluralize("problem", corrected, include_count: true)
        "#{errors_summary}, #{corrected_problems} corrected"
      end

      sig { override.void }
      def run
        Formulary.enable_factory_cache!

        os_arch_combinations = args.os_arch_combinations

        Homebrew.auditing = true
        Utils::Profiling.inject_stats!(FormulaAuditor, /^audit_/) if args.audit_debug?

        new_formula = args.new?
        strict = new_formula || args.strict?
        online = new_formula || args.online?
        tap_audit, skip_style, no_named_args = setup_audit_environment

        audit_formulae, audit_casks = audit_targets

        return ofail "No matching formulae or casks to audit!" if
          [audit_formulae, audit_casks, args.tap].all?(&:blank?)

        # Run tap audits first
        tap_problems = audit_taps(audit_formulae, audit_casks, no_named_args:)

        style_offenses = check_style(new_formula:, strict:) unless skip_style

        # load licenses
        spdx_license_data = SPDX.license_data
        spdx_exception_data = SPDX.exception_data

        formula_problems = audit_formulae.sort.each_with_object({}) do |f, problems|
          path = f.path

          errors = os_arch_combinations.flat_map do |os, arch|
            SimulateSystem.with(os:, arch:) do
              odebug "Auditing Formula #{f} on os #{os} and arch #{arch}"

              # Audit requires full tap source so disable API. We shouldn't do this for taps however so that we
              # don't unnecessarily require a full Homebrew/core clone.
              fa = Homebrew::API.with_api_env(allow_api: !f.core_formula?) do
                FormulaAuditor.new(
                  Formulary.from_path(path),
                  new_formula:, strict:, online:,
                  git:                 args.git?,
                  only:                args.only_cops ? ["style"] : args.only,
                  except:              args.except,
                  style_offenses:      style_offenses&.for_path(path),
                  tap_audit:, spdx_license_data:, spdx_exception_data:
                ).tap(&:audit)
              end

              fa.problems + fa.new_formula_problems
            end
          end.uniq

          problems[[f.full_name, path]] = errors if errors.any?
        end

        require "cask/auditor" if audit_casks.any?

        cask_problems = audit_casks.each_with_object({}) do |cask, problems|
          errors = audit_cask(cask, os_arch_combinations, no_named_args:)

          problems[[cask.full_name, cask.sourcefile_path]] = errors if errors.any?
        end

        report_problems(tap_problems, formula_problems, cask_problems)
      end

      # Only audit the taps containing the requested packages for a named audit.
      sig { params(packages: T.nilable(T::Array[T.any(Formula, Cask::Cask)])).returns(T::Array[Tap]) }
      def taps_to_audit(packages)
        if (tap_name = args.tap)
          Tap.installed.select { |tap| tap == tap_name }
        elsif packages
          Tap.installed & packages.filter_map(&:tap)
        else
          Tap.installed
        end
      end

      sig { returns([T::Array[Formula], T::Array[Cask::Cask]]) }
      def audit_targets
        tap_name = args.tap
        os_arch_combinations = args.os_arch_combinations
        cask_audit_os, cask_audit_arch =
          os_arch_combinations.find { |os, _arch| os != :linux } || os_arch_combinations.fetch(0)

        Homebrew::API.with_no_api_env do # audit requires full Ruby source
          if args.changed?
            changed_packages(cask_audit_os, cask_audit_arch)
          elsif tap_name
            Tap.fetch(tap_name).then do |tap|
              [
                tap.formula_files.map { |path| Formulary.from_path(path) },
                tap.cask_files.filter_map { |path| cask_for_audit(path, cask_audit_os, cask_audit_arch) },
              ]
            end
          elsif args.installed?
            [Formula.installed, Cask::Caskroom.casks]
          elsif args.no_named?
            [Formula.all, Cask::Cask.all]
          else
            if args.named.any? { |named_arg| named_arg.end_with?(".rb", ".jsonc") }
              # This odisabled should probably stick around indefinitely,
              # until at least we have a way to exclude error on these in the CLI parser.
              odisabled "`brew audit [path ...]`",
                        "`brew audit [name ...]`"
            end

            args.named
                .to_formulae_and_casks_with_taps
                .partition { |formula_or_cask| formula_or_cask.is_a?(Formula) }
          end
        end
      end

      sig {
        params(cask: Cask::Cask, os_arch_combinations: T::Array[[Symbol, Symbol]], no_named_args: T::Boolean)
          .returns(T::Array[Cask::Audit::Error])
      }
      def audit_cask(cask, os_arch_combinations, no_named_args:)
        os_arch_combinations.flat_map do |os, arch|
          # Casks have no stanza values for platforms they don't support, so
          # audit them on one they do instead. `depends_on arch` can differ
          # between OSes, so read it on the OS being audited.
          os = :linux if os != :linux && !cask.supports_macos?
          os = :macos if os == :linux && !cask.supports_linux?
          cask_archs = SimulateSystem.with(os:, arch:) { reload_cask(cask) }
                                     .depends_on
                                     .arch
                                     &.map { |cask_arch| cask_arch[:type] }
          arch = OnSystem::ARCH_OPTIONS.find { cask_archs.include?(it) } if cask_archs&.exclude?(arch)

          SimulateSystem.with(os:, arch:) do
            odebug "Auditing Cask #{cask} on os #{os} and arch #{arch}"

            Cask::Auditor.audit(
              reload_cask(cask),
              # For switches, we use `presence` so that `nil` will be passed
              # instead of `false` if they aren't set.
              # This way, we can distinguish between "not set" and "set to false".
              audit_online:   args.online?.presence,
              audit_strict:   args.strict?.presence,
              audit_signing:  nil,
              audit_new_cask: args.new?.presence,
              audit_fix:      args.fix?.presence,
              any_named_args: !no_named_args,
              only:           args.only || [],
              except:         args.except || [],
            ).to_a
          end
        end.uniq
      end

      private

      sig { returns([T::Boolean, T::Boolean, T::Boolean]) }
      def setup_audit_environment
        tap_audit = args.tap.present?
        skip_style = skip_style?(tap_audit:)
        no_named_args = args.changed? || ((args.installed? || args.no_named?) && !tap_audit)

        Utils::GemSetup.install_bundler_gems!(groups: skip_style ? %w[audit ast] : %w[audit ast style])
        require "utils/ast"

        ENV.activate_extensions!
        ENV.setup_build_environment
        [tap_audit, skip_style, no_named_args]
      end

      sig { params(tap_audit: T::Boolean).returns(T::Boolean) }
      def skip_style?(tap_audit:)
        return true if args.skip_style? || args.no_named? || tap_audit

        # Cask audits don't report style offenses, so only check their style to fix it.
        args.cask? && !args.fix?
      end

      # Check style in a single batch run up front for performance.
      sig {
        params(new_formula: T::Boolean, strict: T::Boolean)
          .returns(T.nilable(Style::Offenses))
      }
      def check_style(new_formula:, strict:)
        except_cops = if !args.only_cops && !new_formula
          args.except_cops || (%w[FormulaAuditStrict] unless strict)
        end

        paths = args.named.to_paths
        return if paths.empty?

        Style.check_style_json(paths, fix: args.fix?, except_cops:, only_cops: args.only_cops, debug: args.debug?,
                               verbose: args.verbose?)
      end

      sig {
        params(cask_audit_os: Symbol, cask_audit_arch: Symbol)
          .returns([T::Array[Formula], T::Array[Cask::Cask]])
      }
      def changed_packages(cask_audit_os, cask_audit_arch)
        tap = Tap.from_path(Dir.pwd)
        odie "`brew audit --changed` must be run inside a tap!" if tap.blank?

        audit_formulae = []
        audit_casks = []

        Utils::Git.changed_files(tap.path).each do |file|
          next unless file.end_with?(".rb", ".jsonc")

          absolute_file = File.expand_path(file, tap.path)
          next unless File.exist?(absolute_file)

          if tap.formula_file?(file)
            audit_formulae << Formulary.from_tap_path(absolute_file)
          elsif tap.cask_file?(file) && (cask = cask_for_audit(absolute_file, cask_audit_os, cask_audit_arch))
            audit_casks << cask
          end
        end

        [audit_formulae, audit_casks]
      end

      sig { params(cask: Cask::Cask).returns(Cask::Cask) }
      def reload_cask(cask)
        path = cask.sourcefile_path
        raise Cask::CaskUnavailableError.new(cask.token, "No source file is available for audit.") if path.nil?

        if cask.loaded_from_metadata?
          Cask::CaskLoader.load_from_installed_caskfile(path)
        elsif args.fix? || cask.loaded_from_api?
          Cask::CaskLoader.from_path(path)
        else
          cask.refresh_copy
        end
      end

      sig {
        params(
          path:            T.any(String, Pathname),
          cask_audit_os:   Symbol,
          cask_audit_arch: Symbol,
        ).returns(T.nilable(Cask::Cask))
      }
      def cask_for_audit(path, cask_audit_os, cask_audit_arch)
        if cask_audit_os == :linux
          return if File.extname(path) == ".rb" && Utils::AST::CaskAST.new(Pathname(path).read).depends_on_macos?

          cask = SimulateSystem.with(os: :macos, arch: cask_audit_arch) do
            loaded_cask = Cask::CaskLoader.from_path(path)
            loaded_cask if loaded_cask.supports_linux?
          end
          return unless cask

          SimulateSystem.with(os: :linux, arch: cask_audit_arch) { cask.refresh }
          return cask
        end

        SimulateSystem.with(os: cask_audit_os, arch: cask_audit_arch) { Cask::CaskLoader.from_path(path) }
      end

      Problem = T.type_alias { T::Hash[Symbol, T.nilable(T.any(String, SourceLocation, T::Boolean))] }
      Problems = T.type_alias { T::Hash[[String, T.nilable(Pathname)], T::Array[Problem]] }
      private_constant :Problem, :Problems

      sig {
        params(formulae: T::Array[Formula], casks: T::Array[Cask::Cask], no_named_args: T::Boolean).returns(Problems)
      }
      def audit_taps(formulae, casks, no_named_args:)
        named_packages = [*formulae, *casks] if !args.tap && !no_named_args
        taps_to_audit(named_packages).each_with_object({}) do |tap, problems|
          errors = TapAuditor.new(tap, strict: args.strict?).tap(&:audit).problems
          problems[[tap.name, tap.path]] = errors if errors.any?
        end
      end

      sig { params(problem: Problem).returns([String, T.nilable(SourceLocation)]) }
      def problem_details(problem)
        message, location = problem.fetch_values(:message, :location)
        message = "No audit message provided" unless message.is_a?(String)
        location = nil unless location.is_a?(SourceLocation)
        [message, location]
      end

      sig { params(tap_problems: Problems, formula_problems: Problems, cask_problems: Problems).void }
      def report_problems(tap_problems, formula_problems, cask_problems)
        [tap_problems, formula_problems, cask_problems].each do |results|
          results.each do |(name, path), problems|
            puts name unless args.display_filename?
            problems.each do |problem|
              line = format_problem(problem)
              puts args.display_filename? ? "#{path}: #{line}" : "  #{line}"
            end
          end
        end

        problem_groups = { formula: formula_problems, cask: cask_problems, tap: tap_problems }

        corrected_count = (formula_problems.values + cask_problems.values)
                          .sum { |problems| problems.count { |problem| problem.fetch(:corrected) == true } }

        total_problems_count = problem_groups.values.sum { |problems| problems.values.sum(&:length) }
        return if total_problems_count.zero?

        errors_summary = format_problem_summary(total_problems_count, corrected_count,
                                                problem_groups.transform_values(&:length))

        # Succeed when everything was corrected, as `brew style --fix` does.
        return opoo "#{errors_summary}." if total_problems_count == corrected_count

        ofail "#{errors_summary}."

        return unless GitHub::Actions.env_set?

        annotate_problems(formula_problems, cask_problems)
      end

      sig { params(problem: Problem).returns(String) }
      def format_problem(problem)
        message, location = problem_details(problem)
        status = " #{Formatter.success("[corrected]")}" if problem.fetch(:corrected) == true
        location_label = if location
          column_label = location.column&.to_s&.prepend(", col ")
          "line #{location.line}#{column_label}: "
        end
        indented_message = message.chomp.gsub("\n", "\n    ")
        "* #{location_label}#{indented_message}#{status}"
      end

      sig { params(formula_problems: Problems, cask_problems: Problems).void }
      def annotate_problems(formula_problems, cask_problems)
        formula_problems.merge(cask_problems).each do |(_, path), problems|
          problems.each do |problem|
            next if problem.fetch(:corrected) == true

            message, location = problem_details(problem)
            annotation = GitHub::Actions::Annotation.new(:error, message, file: path,
                                                         line: location&.line, column: location&.column)
            puts annotation if annotation.relevant?
          end
        end
      end
    end
  end
end
