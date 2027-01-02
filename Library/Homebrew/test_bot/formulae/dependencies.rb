# typed: strict
# frozen_string_literal: true

module Homebrew
  module TestBot
    class Formulae
      sig { params(dependencies: T::Array[String]).void }
      def install_padded_prefix_source_dependencies(dependencies)
        return if HOMEBREW_PREFIX.to_s != Utils::Bottles.tag.padded_prefix

        source_dependencies = dependencies.select { |dependency| Formulary.factory(dependency).bottle.nil? }
        return if source_dependencies.empty?

        test "brew", "install", "--formulae", "--build-from-source",
             named_args: source_dependencies
      end

      private

      sig { void }
      def install_ca_certificates_if_needed
        return unless DevelopmentTools.ca_file_substitution_required?

        test "brew", "install", "--formulae", "ca-certificates",
             env: { "HOMEBREW_DEVELOPER" => nil }
      end

      sig { params(formula: Formula, formula_name: String, args: Homebrew::Cmd::TestBotCmd::Args).void }
      def setup_formulae_deps_instances(formula, formula_name, args:)
        conflicts = T.let(formula.conflicts, T::Array[T.any(Formula, Formula::FormulaConflict)])
        formula_recursive_dependencies = formula.recursive_dependencies.map(&:to_formula)
        formula_recursive_dependencies.each do |dependency|
          conflicts += dependency.conflicts
        end

        # If we depend on a versioned formula, make sure to unlink any other
        # installed versions to make sure that we use the right one.
        versioned_dependencies = formula_recursive_dependencies.select(&:versioned_formula?)
        versioned_dependencies.each do |dependency|
          alternative_versions = dependency.versioned_formulae

          begin
            unversioned_name = dependency.name.sub(/@\d+(?:\.\d+)*$/, "")
            alternative_versions << Formula[unversioned_name]
          rescue FormulaUnavailableError
            nil
          end

          unneeded_alternative_versions = alternative_versions - formula_recursive_dependencies
          conflicts += unneeded_alternative_versions
        end

        unlink_formulae = conflicts.map(&:name)
        unlink_conflicting_formulae(unlink_formulae)

        info_header "Determining dependencies..."
        installed = Utils.safe_popen_read("brew", "list", "--formula", "--full-name").split("\n")
        dependencies =
          Utils.safe_popen_read("brew", "deps", "--formula",
                                "--include-build",
                                "--include-test",
                                "--full-name",
                                formula_name)
               .split("\n")
        installed_dependencies = installed & dependencies
        installed_dependencies.each do |name|
          link_formula = Formulary.factory(name)
          next if link_formula.keg_only?
          next if link_formula.linked_keg.exist?
          next if unlink_formulae.include?(name)

          test "brew", "link", name
        end

        dependencies -= installed
        @unchanged_dependencies = dependencies - @testing_formulae
        unless @unchanged_dependencies.empty?
          test "brew", "fetch", "--formulae", "--retry",
               *@unchanged_dependencies
          install_padded_prefix_source_dependencies(@unchanged_dependencies)
        end

        changed_dependencies = dependencies - @unchanged_dependencies
        unless changed_dependencies.empty?
          test "brew", "fetch", "--formulae", "--retry", "--build-from-source",
               *changed_dependencies

          ignore_failures = !args.test_default_formula? && changed_dependencies.any? do |dep|
            !bottled?(Formulary.factory(dep), no_older_versions: true)
          end

          # Install changed dependencies as new bottles so we don't have
          # checksum problems. We have to install all `changed_dependencies`
          # in one `brew install` command to make sure they are installed in
          # the right order.
          test("brew", "install", "--formulae", "--build-from-source",
               named_args:      changed_dependencies,
               ignore_failures:)
          # Run postinstall on them because the tested formula might depend on
          # this step
          test "brew", "postinstall", named_args: changed_dependencies, ignore_failures:
        end

        runtime_or_test_dependencies =
          Utils.safe_popen_read("brew", "deps", "--formula", "--include-test", formula_name)
               .split("\n")
        build_dependencies = dependencies - runtime_or_test_dependencies
        @unchanged_build_dependencies = build_dependencies - @testing_formulae
      end

      sig { params(unlink_formulae: T::Array[String]).void }
      def unlink_conflicting_formulae(unlink_formulae)
        unlink_formulae.uniq.each do |name|
          unlink_formula = Formulary.factory(name)
          next unless unlink_formula.latest_version_installed?
          next unless unlink_formula.linked_keg.exist?

          test "brew", "unlink", name
        end
      end
    end
  end
end
