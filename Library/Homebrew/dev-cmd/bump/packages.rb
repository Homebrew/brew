# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Bump
      private

      sig { params(formulae_and_casks: T::Array[T.any(Formula, Cask::Cask)]).void }
      def handle_formulae_and_casks(formulae_and_casks)
        Livecheck.load_other_tap_strategies(formulae_and_casks)

        ambiguous_casks = []
        if !args.formula? && !args.cask?
          ambiguous_casks = formulae_and_casks
                            .group_by { |item| Livecheck.package_or_resource_name(item, full_name: true) }
                            .values
                            .select { |items| items.length > 1 }
                            .flatten
                            .grep(Cask::Cask)
        end

        ambiguous_names = []
        unless args.full_name?
          ambiguous_names = (formulae_and_casks - ambiguous_casks)
                            .group_by { |item| Livecheck.package_or_resource_name(item) }
                            .values
                            .select { |items| items.length > 1 }
                            .flatten
        end

        consecutive_github_api_errors = 0
        formulae_and_casks.each_with_index do |formula_or_cask, i|
          puts if i.positive?
          next if skip_ineligible_package!(formula_or_cask)

          use_full_name = args.full_name? || ambiguous_names.include?(formula_or_cask)
          name = Livecheck.package_or_resource_name(formula_or_cask, full_name: use_full_name)
          consecutive_github_api_errors = bump_package(
            formula_or_cask, name, ambiguous_cask:     ambiguous_casks.include?(formula_or_cask),
                                   consecutive_errors: consecutive_github_api_errors
          )
        end
      end

      sig {
        params(formula_or_cask: T.any(Formula, Cask::Cask), name: String, ambiguous_cask: T::Boolean,
               consecutive_errors: Integer)
          .returns(Integer)
      }
      def bump_package(formula_or_cask, name, ambiguous_cask:, consecutive_errors:)
        repository = if formula_or_cask.is_a?(Formula)
          Repology::HOMEBREW_CORE
        else
          Repology::HOMEBREW_CASK
        end

        package_data = Repology.single_package_query(name, repository:) unless skip_repology?(formula_or_cask)

        github_api_retries = 0
        # Proposals don't need the downloads, which would otherwise fill the disk.
        downloads = HOMEBREW_CACHE/"downloads"
        existing_downloads = downloads.glob("*") if args.write_pr_to
        begin
          retrieve_and_display_info_and_open_pr(
            formula_or_cask,
            name,
            package_data&.values&.first || [],
            ambiguous_cask:,
          )
          0
        rescue GitHub::API::RateLimitExceededError => e
          GitHub::API.sleep_for_rate_limit(e)
          retry
        rescue GitHub::API::AuthenticationFailedError
          # Retrying this for the remaining packages cannot succeed, so stop now.
          raise
        rescue GitHub::API::Error => e
          github_api_retries += 1
          if github_api_retries <= MAX_GITHUB_API_RETRIES
            Utils.exponential_backoff_sleep(github_api_retries) do |wait|
              onoe "#{name}: retrying in #{wait}s after a GitHub API error: #{e}"
            end
            retry
          end

          consecutive_errors += 1
          if consecutive_errors >= MAX_CONSECUTIVE_GITHUB_API_ERRORS
            odie "Aborting after #{consecutive_errors} consecutive GitHub API errors: #{e}"
          end

          onoe "#{name}: skipped after a GitHub API error: #{e}"
          consecutive_errors
        ensure
          (downloads.glob("*") - existing_downloads).each { FileUtils.rm_rf it } if existing_downloads
        end
      end
    end
  end
end
