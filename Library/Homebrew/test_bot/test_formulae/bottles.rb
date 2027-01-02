# typed: strict
# frozen_string_literal: true

module Homebrew
  module TestBot
    class TestFormulae
      protected

      sig {
        params(
          formula_name: String,
          bottle_dir:   Pathname,
          ext:          String,
          bottle_tag:   String,
        ).returns(T::Array[Pathname])
      }
      def bottle_glob(formula_name, bottle_dir = Pathname.pwd, ext = ".tar.gz", bottle_tag: Utils::Bottles.tag.to_s)
        bottle_dir.glob("#{formula_name}--*.#{bottle_tag}.bottle*#{ext}")
      end

      sig {
        params(
          formula_name:                String,
          testing_formulae_dependents: T::Boolean,
          dry_run:                     T::Boolean,
          bottle_dir:                  Pathname,
        ).returns(T::Boolean)
      }
      def install_formula_from_bottle!(formula_name, testing_formulae_dependents:, dry_run:,
                                       bottle_dir: Pathname.pwd)
        bottle_filename = bottle_glob(formula_name, bottle_dir).first
        if bottle_filename.blank?
          if testing_formulae_dependents && !dry_run
            raise "Failed to find bottle for '#{formula_name}'."
          elsif !dry_run
            return false
          end

          bottle_filename = "$BOTTLE_FILENAME"
        end

        install_args = []
        install_args += %w[--ignore-dependencies --skip-post-install] if testing_formulae_dependents
        test "brew", "install", *install_args, bottle_filename.to_s
        install_step = steps.fetch(-1)

        if !dry_run && !testing_formulae_dependents && install_step.passed?
          report_bottle_cache_hit(formula_name, bottle_dir)
        end
        return install_step.passed? if !testing_formulae_dependents || !install_step.passed?

        test "brew", "unlink", formula_name
        puts

        install_step.passed?
      end

      sig { params(formula: Formula, no_older_versions: T::Boolean).returns(T::Boolean) }
      def bottled?(formula, no_older_versions: false)
        # If a formula has an `:all` bottle, then all its dependencies have
        # to be bottled too for us to use it.
        if formula.bottle_specification.tag?(Utils::Bottles.tag(:all))
          formula.deps.all? do |dep|
            bottle_no_older_versions = no_older_versions && (!dep.test? || dep.build?)
            bottled?(dep.to_formula, no_older_versions: bottle_no_older_versions)
          end
        else
          formula.bottle_specification.tag?(Utils::Bottles.tag, no_older_versions:)
        end
      end

      sig {
        params(
          formula:           Formula,
          built_formulae:    T::Enumerable[String],
          no_older_versions: T::Boolean,
        ).returns(T::Boolean)
      }
      def bottled_or_built?(formula, built_formulae, no_older_versions: false)
        [formula, *formula.runtime_formula_dependencies(read_from_tab: false, undeclared: false)].all? do |dependency|
          bottled?(dependency, no_older_versions:) || built_formulae.include?(dependency.full_name)
        end
      end

      sig { params(formula_name: String, reason: String).void }
      def skipped(formula_name, reason)
        @skipped_or_failed_formulae << formula_name

        puts Formatter.headline(
          "#{Formatter.warning("SKIPPED")} #{Formatter.identifier(formula_name)}",
          color: :yellow,
        )
        opoo reason
      end

      sig { params(formula_name: String, reason: String, ignore_failures: T::Boolean).void }
      def failed(formula_name, reason, ignore_failures: false)
        return skipped(formula_name, reason) if ignore_failures

        @skipped_or_failed_formulae << formula_name

        puts Formatter.headline(
          "#{Formatter.error("FAILED")} #{Formatter.identifier(formula_name)}",
          color: :red,
        )
        onoe reason
      end

      private

      sig { params(formula_name: String, bottle_dir: Pathname).void }
      def report_bottle_cache_hit(formula_name, bottle_dir)
        bottle_hash = local_bottle_hash(formula_name, bottle_dir:)
        bottle_revision = bottle_hash&.dig(formula_name, "formula", "tap_git_revision")
        bottle_header = "Bottle cache hit"
        bottle_commit_details = if @fetched_refs&.include?(bottle_revision)
          Utils.safe_popen_read(git, "-C", repository, "show", "--no-patch", "--format=reference", bottle_revision)
        else
          bottle_revision
        end
        bottle_message = "Bottle for #{formula_name} built at #{bottle_commit_details}".strip

        if GitHub::Actions.env_set?
          puts GitHub::Actions::Annotation.new(
            :notice,
            bottle_message,
            file:  bottle_hash&.dig(formula_name, "formula", "tap_git_path"),
            title: bottle_header,
          )
        else
          ohai bottle_header, bottle_message
        end
      end
    end
  end
end
