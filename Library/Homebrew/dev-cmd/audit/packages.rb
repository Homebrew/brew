# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Audit
      sig { override.void }
      def run
        args = self.args
        Formulary.enable_factory_cache!

        os_arch_combinations = args.os_arch_combinations

        Homebrew.auditing = true
        Utils::Profiling.inject_stats!(FormulaAuditor, /^audit_/) if args.audit_debug?

        new_formula = args.new?
        tap_name = args.tap
        strict = new_formula || args.strict?
        online = new_formula || args.online?
        skip_style = args.skip_style? || args.no_named? || tap_name.present?
        no_named_args = args.changed? || (tap_name.blank? && (args.installed? || args.no_named?)) || false

        gem_groups = ["audit", "ast"]
        gem_groups << "style" unless skip_style
        Utils::GemSetup.install_bundler_gems!(groups: gem_groups)
        require "utils/ast"

        ENV.activate_extensions!
        ENV.setup_build_environment

        audit_formulae, audit_casks = audit_targets

        return ofail "No matching formulae or casks to audit!" if
          audit_formulae.empty? && audit_casks.empty? && !tap_name

        style_files = args.named.to_paths unless skip_style

        only_cops = args.only_cops
        except_cops = if !only_cops && !new_formula
          args.except_cops || (%w[FormulaAuditStrict] unless strict)
        end

        # Run tap audits first
        named_arg_taps = [*audit_formulae, *audit_casks].map(&:tap).uniq if !tap_name && !no_named_args
        tap_problems = Tap.installed.each_with_object({}) do |tap, problems|
          next if tap_name && tap != tap_name
          next if named_arg_taps&.exclude?(tap)

          errors = TapAuditor.new(tap, strict: args.strict?).tap(&:audit).problems
          problems[[tap.name, tap.path]] = errors if errors.any?
        end

        # Check style in a single batch run up front for performance
        if style_files
          style_offenses = Style.check_style_json(
            style_files,
            fix:         args.fix?,
            except_cops:,
            only_cops:,
            debug:       args.debug?,
            verbose:     args.verbose?,
          )
        end
        # load licenses
        spdx_license_data = SPDX.license_data
        spdx_exception_data = SPDX.exception_data

        formula_problems = audit_formulae.sort.each_with_object({}) do |f, problems|
          path = f.path

          errors = os_arch_combinations.flat_map do |os, arch|
            SimulateSystem.with(os:, arch:) do
              odebug "Auditing Formula #{f} on os #{os} and arch #{arch}"

              audit_proc = proc do
                FormulaAuditor.new(
                  Formulary.from_path(path),
                  new_formula:,
                  strict:,
                  online:,
                  git:                 args.git?,
                  only:                only_cops ? ["style"] : args.only,
                  except:              args.except,
                  style_offenses:      style_offenses&.for_path(path),
                  tap_audit: tap_name.present?,
                  spdx_license_data:,
                  spdx_exception_data:,
                ).tap(&:audit)
              end

              # Audit requires full Ruby source so disable API. We shouldn't do this for taps however so that we
              # don't unnecessarily require a full Homebrew/core clone.
              fa = if f.core_formula?
                Homebrew::API.with_no_api_env(&audit_proc)
              elsif Homebrew::EnvConfig.automatically_set_no_install_from_api?
                with_env(
                  HOMEBREW_NO_INSTALL_FROM_API:                   nil,
                  HOMEBREW_AUTOMATICALLY_SET_NO_INSTALL_FROM_API: nil,
                  &audit_proc
                )
              else
                audit_proc.call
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

        [tap_problems, formula_problems, cask_problems].each { |problems| print_problems(problems) }

        problem_groups = { formula: formula_problems, cask: cask_problems, tap: tap_problems }

        corrected_count = (formula_problems.values + cask_problems.values)
                          .sum { |problems| problems.count { |problem| problem.fetch(:corrected) } }

        total_problems_count = problem_groups.values.sum { |problems| problems.values.sum(&:length) }
        return if total_problems_count.zero?

        errors_summary = format_problem_summary(total_problems_count, corrected_count,
                                                problem_groups.transform_values(&:length))

        # Succeed when everything was corrected, as `brew style --fix` does.
        if total_problems_count == corrected_count
          opoo "#{errors_summary}."
        else
          ofail "#{errors_summary}."
        end

        return unless GitHub::Actions.env_set?

        formula_problems.merge(cask_problems).each do |(_, path), problems|
          problems.each do |problem|
            next if problem[:corrected]

            annotation = GitHub::Actions::Annotation.new(
              :error,
              problem[:message],
              file:   path,
              line:   problem[:location]&.line,
              column: problem[:location]&.column,
            )
            puts annotation if annotation.relevant?
          end
        end
      end
    end
  end
end
