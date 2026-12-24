# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class FetchCmd
      # A formula's `fetch` runs in the build environment, so it needs the
      # dependencies that `build.rb` would put on `PATH` to be installed.
      sig { params(formula: Formula).void }
      def run_fetch_hook(formula)
        formula = Homebrew::API::Formula.source_download_formula(formula) if formula.loaded_from_api?
        return unless formula.fetch_defined?

        unsupported_os_requirement = formula.requirements.find do |requirement|
          next if requirement.optional?
          next if requirement.test? && !requirement.build?

          (requirement.is_a?(MacOSRequirement) || requirement.is_a?(LinuxRequirement)) && !requirement.satisfied?
        end
        if unsupported_os_requirement
          odebug "Not running #{formula.full_name}'s `fetch` as it requires #{unsupported_os_requirement.display_s}"
          return
        end

        missing_dependencies = formula.recursive_dependencies do |_dependent, dependency|
          next Dependable::PRUNE if dependency.implicit? || dependency.optional?
          next Dependable::PRUNE if dependency.test? && !dependency.build?
        end.map(&:to_formula).reject(&:any_version_installed?)
        if missing_dependencies.present?
          missing_names = missing_dependencies.map(&:full_name).join(", ")
          odebug <<~EOS
            Not running #{formula.full_name}'s `fetch` as these dependencies are not installed:
              #{missing_names}
            Install them first with:
              brew install --only-dependencies #{formula.full_name}
          EOS
          return
        end

        FormulaInstaller.new(
          formula,
          build_from_source_formulae: args.build_from_source_formulae,
          force_bottle:               args.force_bottle?,
          **{ debug: args.debug?, quiet: args.quiet?, verbose: args.verbose? }.compact,
        ).run_fetch
      end

      private

      sig { returns(DownloadQueue) }
      def download_queue
        retries = args.retry? ? FETCH_MAX_TRIES : 1
        @download_queue ||= T.let(DownloadQueue.new(retries:, force: args.force?), T.nilable(DownloadQueue))
      end
    end
  end
end
