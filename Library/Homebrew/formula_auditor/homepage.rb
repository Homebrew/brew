# typed: strict
# frozen_string_literal: true

module Homebrew
  class FormulaAuditor
    sig { void }
    def audit_homepage
      homepage = formula.homepage

      return if homepage.blank?
      return if SharedAudits.homepage_browsed_recently?(formula.homepage_browsed)

      return unless @online

      return if formula.tap&.audit_exception :cert_error_allowlist, formula.name, homepage

      return unless DevelopmentTools.curl_handles_most_https_certificates?

      # Skip gnu.org and nongnu.org audit on GitHub runners
      # See issue: https://github.com/Homebrew/homebrew-core/issues/206757
      github_runner = GitHub::Actions.env_set? && !ENV["GITHUB_ACTIONS_HOMEBREW_SELF_HOSTED"]
      return if homepage.match?(%r{^https?://www\.(?:non)?gnu\.org/.+}) && github_runner

      use_homebrew_curl = @specs.any? { |spec| spec.using == :homebrew_curl }

      if (http_content_problem = curl_check_http_content(
        homepage,
        SharedAudits::URL_TYPE_HOMEPAGE,
        user_agents:       [:browser, :default],
        check_content:     true,
        strict:            @strict || false,
        use_homebrew_curl:,
      ))
        problem http_content_problem
      end
    end

    sig { void }
    def audit_homepage_domain_age
      return unless @core_tap
      return unless @new_formula

      homepage = formula.homepage
      return if homepage.blank?

      new_domain_problem = SharedAudits.new_domain_problem(homepage)
      problem new_domain_problem if new_domain_problem
    end

    sig { void }
    def audit_self_submission
      return unless @core_tap
      return unless @new_formula
      return unless @online

      self_submission_problem = SharedAudits.self_submission_problem(self_submission_urls)
      new_formula_problem self_submission_problem if self_submission_problem
    end

    sig { void }
    def audit_livecheck_required
      return unless @core_tap
      return unless @new_formula

      livecheck_required_problem = SharedAudits.livecheck_required_problem(formula)
      new_formula_problem livecheck_required_problem if livecheck_required_problem
    end

    sig { void }
    def audit_wayback_url
      return unless @core_tap
      return if formula.deprecated? || formula.disabled?

      regex = %r{^https?://web\.archive\.org}
      problem_prefix = "Formula with an Internet Archive Wayback Machine"

      if (stable = formula.stable) && regex.match?(stable.url)
        problem "#{problem_prefix} `url` should be deprecated with `:repo_removed`"
      end

      if regex.match?(formula.homepage)
        problem "#{problem_prefix} `homepage` should find an alternative `homepage` or be deprecated."
      end

      return unless (head = formula.head)
      return unless regex.match?(head.url)

      problem "Remove Internet Archive Wayback Machine `head` URL"
    end

    private

    sig { params(repo_owner: String).returns(T::Boolean) }
    def self_submission?(repo_owner)
      return false if repo_owner.blank?

      SharedAudits.self_submission_for_repo_owner?(repo_owner) ||
        !SharedAudits.commit_email_domain_match(self_submission_urls).nil?
    end

    sig { returns(T::Hash[Symbol, T.nilable(String)]) }
    def self_submission_urls
      { homepage: formula.homepage, url: formula.stable&.url, head: formula.head&.url }
    end
  end
end
