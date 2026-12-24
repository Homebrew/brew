# typed: strict
# frozen_string_literal: true

module Homebrew
  module TestBot
    class Formulae
      private

      sig { params(formula_name: String, args: Homebrew::Cmd::TestBotCmd::Args).void }
      def formula!(formula_name, args:)
        cleanup_during!(@testing_formulae, args:)

        test_header(:Formulae, method: "formula!(#{formula_name})")

        formula = Formulary.factory(formula_name)
        begin
          if formula.disabled?
            skipped formula_name, "#{formula.full_name} has been disabled."
            return
          end

          new_formula = @added_formulae.include?(formula_name)
          annotate_added_dependencies(formula) unless new_formula

          test "brew", "deps", "--tree", "--prune", "--annotate", "--include-build", "--include-test",
               named_args: formula_name

          deps_without_compatible_bottles = formula.deps.map(&:to_formula)
          deps_without_compatible_bottles.reject! do |dep|
            bottled_or_built?(dep, @built_formulae - @skipped_or_failed_formulae)
          end
          bottled_on_current_version = bottled?(formula, no_older_versions: true)

          if deps_without_compatible_bottles.present? && !bottled_on_current_version
            message = <<~EOS
              #{formula_name} has dependencies without compatible bottles:
                #{deps_without_compatible_bottles.join("\n  ")}
            EOS
            skipped formula_name, message
            return
          end

          ignore_failures = !args.test_default_formula? && !bottled_on_current_version && !new_formula

          unless build_bottle?(formula, args:)
            if GitHub::Actions.env_set?
              puts GitHub::Actions::Annotation.new(
                :warning,
                "#{formula} has unbottled dependencies, so a bottle will not be built.",
                title: "No bottle built for #{formula}",
                file:  formula.path.to_s.delete_prefix("#{repository}/"),
              )
            else
              onoe "Not building a bottle for #{formula} because it has unbottled dependencies."
            end

            skipped formula_name, "No bottle built."
            return
          end

          # Online checks are a bit flaky and less useful for PRs that modify multiple formulae.
          skip_online_checks = args.skip_online_checks? || (@testing_formulae_count > 5)

          audit = audit_command(:formula, formula_name, args:, new_package: new_formula, online: !skip_online_checks)

          # This needs to be done before any network operation.
          install_ca_certificates_if_needed

          if (messages = unsatisfied_requirements_messages(formula))
            fetch(:formula, formula_name, args:)
            test(*audit)

            skipped formula_name, messages
            return
          end

          deps = formula.deps.to_a.reject(&:optional?).uniq
          reqs = formula.requirements.to_a.reject(&:optional?).uniq

          install_curl_if_needed(formula)
          install_mercurial_if_needed(deps, reqs)
          install_subversion_if_needed(deps, reqs)
          setup_formulae_deps_instances(formula, formula_name, args:)

          test "brew", "uninstall", "--formula", "--force", formula_name if formula.latest_version_installed?

          install_args = ["--verbose", "--formula", "--build-bottle"]

          # Don't care about e.g. bottle failures for dependencies.
          test "brew", "install", "--only-dependencies", *install_args, formula_name,
               env: { "HOMEBREW_DEVELOPER" => nil }

          info_header "Starting tests for #{formula_name}"

          fetch(:formula, formula_name, args:)

          env = {}
          env["HOMEBREW_GIT_PATH"] = nil if deps.any? do |d|
            d.name == "git" && (!d.test? || d.build?)
          end

          install_step_passed = formula_installed_from_bottle =
            artifact_cache_valid?(formula) &&
            verify_local_bottles && # Checking the artifact cache loads formulae, so do this check second.
            install_formula_from_bottle!(formula_name,
                                         bottle_dir:                  artifact_cache,
                                         testing_formulae_dependents: false,
                                         dry_run:                     args.dry_run?)

          install_step_passed ||= begin
            test("brew", "install", *install_args,
                 named_args:      formula_name,
                 env:             env.merge({ "HOMEBREW_DEVELOPER" => nil }),
                 ignore_failures:, report_analytics: true)
            steps.fetch(-1).passed?
          end

          livecheck(formula) if !args.skip_livecheck? && !skip_online_checks

          test "brew", "style", "--formula", formula_name, report_analytics: true
          test(*audit, report_analytics: true) unless formula.deprecated?
          unless install_step_passed
            failed(formula_name, "install failed", ignore_failures:)

            return
          end

          if formula_installed_from_bottle
            relocate_bottle_artifacts(bottle_glob(formula_name, artifact_cache, ".{json,tar.gz}"), Pathname.pwd)
          else
            bottle_reinstall_formula(formula, new_formula, args:)
          end
          @built_formulae << formula.full_name
          test_linkage_and_formula(formula, formula_name, deps, args:, ignore_failures:)
        ensure
          @tested_formulae_count += 1
          cleanup_bottle_etc_var(formula) if cleanup?(args)

          # Keep tested formulae usable by subsequent tests and Homebrew itself.
          if @unchanged_dependencies.present? && formula.latest_version_installed?
            @unchanged_dependencies -= formula.runtime_formula_dependencies.map(&:full_name)
          end
          if @unchanged_dependencies.present?
            test "brew", "uninstall", "--formulae", "--force", "--ignore-dependencies", *@unchanged_dependencies
          end
        end
      end
    end
  end
end
