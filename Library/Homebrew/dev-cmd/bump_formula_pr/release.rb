# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class BumpFormulaPr
      # Update resources and identify changes requiring manual review.
      sig { params(commit_formula: Formula, new_contents: String, new_formula_version: Version).returns(T::Array[String]) }
      def resource_checkboxes(commit_formula, new_contents, new_formula_version)
        formula_checkboxes = []
        resource_update_results = {}
        unless args.dry_run?
          resources_checked = PyPI.update_python_resources! reload_formula(commit_formula, new_contents),
                                                            version:                  new_formula_version.to_s,
                                                            package_name:             args.python_package_name,
                                                            extra_packages:           args.python_extra_packages,
                                                            exclude_packages:         args.python_exclude_packages,
                                                            install_dependencies:     args.install_dependencies?,
                                                            quiet:                    args.quiet?,
                                                            ignore_non_pypi_packages: true

          resource_versions = parse_resource_versions_arg
          resource_update_results.merge!(
            update_matching_version_resources!(commit_formula,
                                               version:           new_formula_version.to_s,
                                               resource_versions:),
          )

          if resource_versions.present?
            resource_update_results.merge!(
              update_resources!(commit_formula, resource_versions:),
            )
          end
        end

        checked_statuses = [:success, :up_to_date, :downgraded]
        failed_updates = resource_update_results.reject { |_, v| checked_statuses.include?(v) }
        downgraded_resources = resource_update_results.select { |_, v| v == :downgraded }

        # Check if there are any resources that still need manual update:
        unchecked_resources = unchecked_resources(commit_formula, resource_update_results)

        if failed_updates.any? || (!resources_checked && unchecked_resources.any?)
          formula_checkboxes << "- [ ] `resource` blocks have been checked for updates."

          if failed_updates.any?
            update_errors = failed_updates.map do |name, status|
              "  - Resource `#{name}` failed to auto-update (#{status})."
            end.join("\n")
            formula_checkboxes << "#{update_errors}\n"
          end
        end

        if downgraded_resources.any?
          resource_names = downgraded_resources.keys.map { |name| "`#{name}`" }.join(", ")
          verb = downgraded_resources.one? ? "was" : "were"
          formula_checkboxes <<
            "**Warning:** #{resource_names} #{verb} " \
            "downgraded to match the latest upstream version."
        end

        annotation_comments = %w[TODO FIXME]
        if annotation_comments.any? { |s| new_contents.include?("#{s}:") }
          formula_checkboxes << "- [ ] TODO and FIXME comments have been checked."
        end

        formula_checkboxes
      end

      # Include each upstream release's notes once per pull request.
      sig { params(new_url: T.nilable(String), added_release_info: T::Set[String]).returns(String) }
      def github_release_notes(new_url, added_release_info)
        if new_url =~ %r{^https://github\.com/([\w-]+)/([\w-]+)/archive/refs/tags/(v?[.0-9]+)\.tar\.}
          owner = Regexp.last_match(1)
          repo = Regexp.last_match(2)
          tag = Regexp.last_match(3)
          release_id = "#{owner}/#{repo}/#{tag}"
          release_url = "#{GitHub::API_URL}/repos/#{owner}/#{repo}/releases/tags/#{tag}"
          github_release_data = begin
            GitHub::API.open_rest(release_url)
          rescue GitHub::API::HTTPNotFoundError
            # If this is a 404: we can't do anything.
            nil
          rescue GitHub::API::AuthenticationFailedError => e
            raise unless e.message.match?(GitHub::API::GITHUB_IP_ALLOWLIST_ERROR)

            # An organisation's IP allow list only applies to authenticated requests,
            # so public release data can still be read without credentials.
            # Errors from this retry are not rescued: missing release notes should fail the bump.
            GitHub::API.open_rest(release_url, authenticated: false)
          end

          if github_release_data.present? && github_release_data["body"].present? &&
             added_release_info.exclude?(release_id)
            pre = "pre" if github_release_data["prerelease"].present?
            # Avoid creating cross-references on upstream issues and pull requests.
            body = github_release_data["body"].gsub(URI::RFC2396_PARSER.make_regexp(%w[http https])) do |url|
              url.sub(%r{\Ahttps?://github\.com/(?=[\w-]+/[\w.-]+/(?:issues|pull)/\d+)}i, "https://redirect.github.com/")
            end
            # maximum length of PR body is 65,536 characters so let's truncate release notes to half of that.
            body = Formatter.truncate(body, max: 32_768)

            # Ensure the URL is properly HTML encoded to handle any quotes or other special characters
            html_url = CGI.escapeHTML(github_release_data["html_url"])

            added_release_info << release_id
            return <<~XML
              <details>
                <summary>#{pre}release notes</summary>
                <pre>#{body}</pre>
                <p>View the full release notes at <a href="#{html_url}">#{html_url}</a>.</p>
              </details>
            XML

          end
        end

        ""
      end

      private

      sig {
        params(commit_formula: Formula, resource_update_results: T::Hash[String, Symbol])
          .returns(T::Array[Resource])
      }
      def unchecked_resources(commit_formula, resource_update_results)
        commit_formula.resources.select do |resource|
          next false if resource.name.start_with?("homebrew-")
          next false if resource_update_results.key?(resource.name)
          next false if resource.livecheck.formula == :parent

          true
        end
      end

      sig {
        params(formula: Formula, tap_remote_repo: String, state: T.nilable(String),
               version: T.nilable(String)).void
      }
      def check_pull_requests(formula, tap_remote_repo, state: nil, version: nil)
        tap = formula.tap
        return if tap.nil?

        # if we haven't already found open requests, try for an exact match across all pull requests
        GitHub.check_for_duplicate_pull_requests(
          formula.name, tap_remote_repo,
          version:,
          state:,
          file:         formula.path.relative_path_from(tap.path).to_s,
          quiet:        args.quiet?,
          official_tap: tap.official?
        )
      end
    end
  end
end
