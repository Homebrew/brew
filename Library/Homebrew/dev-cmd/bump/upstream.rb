# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Bump
      sig {
        params(
          formula_or_cask: T.any(Formula, Cask::Cask),
          state:           T.nilable(String),
          version:         T.nilable(String),
        ).returns T.nilable(T.any(T::Array[String], String))
      }
      def retrieve_pull_requests(formula_or_cask, state: nil, version: nil)
        tap_remote_repo = formula_or_cask.tap&.remote_repository || formula_or_cask.tap&.full_name
        odie "unexpected nil tap remote repository" if tap_remote_repo.nil?

        # Pull request titles use the short name and the search is already scoped
        # to the tap's repository, so a fully-qualified name would never match.
        name = Livecheck.package_or_resource_name(formula_or_cask)

        pull_requests = begin
          GitHub.fetch_pull_requests(name, tap_remote_repo, state:, version:)
        rescue GitHub::API::ValidationFailedError => e
          odebug "Error fetching pull requests for #{formula_or_cask} #{name}: #{e}"
          nil
        end
        return if pull_requests.blank?

        # If a version is provided, we keep all matches in case a contributor has
        # opened a PR with a non-standard title, e.g. "<name>: update to <version>".
        # Otherwise, filter results to reduce false positives. The filter is still
        # loose enough to allow synced formulae, e.g. "<name> <n2> ... <version>",
        # and titles with parentheses, e.g. "<name> <version> (<extra-message>)"
        if version.blank?
          pull_requests.select! do |pr|
            (title = pr["title"]) && title.start_with?("#{name} ") && title.exclude?(": ")
          end
          return if pull_requests.blank?
        end

        pull_requests.map { |pr| "#{pr["title"]} (#{Formatter.url(pr["html_url"])})" }.join(", ")
      end

      private

      sig {
        params(package: T.any(Formula, Cask::Cask), current: Version, latest: T.nilable(T.any(Version, String)),
               repology: T.nilable(Version))
          .returns(T.nilable(T.any(Version, String)))
      }
      def upstream_version(package, current, latest, repology)
        if (latest.is_a?(Version) && Livecheck::LivecheckVersion.create(package, latest) >=
                                       Livecheck::LivecheckVersion.create(package, current)) ||
           current == "latest" || message?(latest)
          return latest if latest.present?
        elsif repology && repology > current
          return repology
        end

        # Fall back to the upstream version if there isn't a new version
        # value at this point, as this will allow us to surface an upstream
        # version that's lower than the current version.
        latest.is_a?(Version) ? latest : repology
      end

      sig { params(formula_or_cask: T.any(Formula, Cask::Cask)).returns(T::Boolean) }
      def skip_repology?(formula_or_cask)
        return true unless args.repology?

        (ENV["CI"].present? && (args.open_pr? || args.write_pr_to.present?) && formula_or_cask.livecheck_defined?) ||
          (formula_or_cask.is_a?(Formula) && formula_or_cask.versioned_formula?)
      end

      # Returns the new version (or a message string) and the newest upstream
      # version skipped due to the release cooldown, if any.
      sig {
        params(
          formula_or_cask: T.any(Formula, Cask::Cask),
          current:         Version,
        ).returns([T.any(Version, String), T.nilable(Version)])
      }
      def livecheck_result(formula_or_cask, current)
        name = Livecheck.package_or_resource_name(formula_or_cask)

        referenced_formula_or_cask, = Livecheck.resolve_livecheck_reference(
          formula_or_cask,
          full_name: false,
          debug:     false,
        )

        # Check skip conditions for a referenced formula/cask
        if referenced_formula_or_cask
          skip_info = Livecheck::SkipConditions.referenced_skip_information(
            referenced_formula_or_cask,
            name,
            full_name: false,
          )
        end

        skip_info ||= Livecheck::SkipConditions.skip_information(
          formula_or_cask,
          full_name: false,
        )

        if skip_info
          skip_status = skip_info[:status]
          skip_messages = skip_info[:messages]
          skip_message = skip_messages.join("; ") if skip_messages.present?
          return "error: #{skip_message}", nil if skip_status == "error" && skip_message

          detail = skip_message || skip_status
          return "skipped - #{detail}", nil
        end

        versions = Livecheck.bump_versions(formula_or_cask, current, referenced_formula_or_cask:)
        return "unable to get versions", nil unless versions

        version, cooldown_skipped = versions
        # Keep the current version when every eligible update is in cooldown.
        version ||= current if cooldown_skipped
        [version || "unable to get throttled versions", cooldown_skipped]
      rescue => e
        ["error: #{e}", nil]
      end
    end
  end
end
