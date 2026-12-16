# typed: strict
# frozen_string_literal: true

require "livecheck/livecheck"
require "system_command"
require "timeout"
require "utils/curl"
require "utils/github/api"
require "utils/shared_audits/domains"
require "utils/shared_audits/forgejo"
require "utils/shared_audits/github"
require "utils/shared_audits/gitlab"
require "utils/shared_audits/submissions"

# Auditing functions for rules common to both casks and formulae.
module SharedAudits
  URL_TYPE_HOMEPAGE = "homepage URL"
  GITHUB_NOTABILITY_THRESHOLDS = T.let({ forks: 30, watchers: 30, stars: 75 }.freeze, T::Hash[Symbol, Integer])
  GITLAB_NOTABILITY_THRESHOLDS = T.let({ forks: 30, stars: 75 }.freeze, T::Hash[Symbol, Integer])
  BITBUCKET_NOTABILITY_THRESHOLDS = T.let({ forks: 30, watchers: 75 }.freeze, T::Hash[Symbol, Integer])
  FORGEJO_NOTABILITY_THRESHOLDS = T.let({ forks: 30, watchers: 30, stars: 75 }.freeze, T::Hash[Symbol, Integer])
  NOTABILITY_REPOSITORY_REGEXES = T.let({
    github:    %r{\Ahttps?://github\.com/([^/]+)/([^/]+)/?.*},
    gitlab:    %r{\Ahttps?://gitlab\.com/([^/]+)/([^/]+)/?.*},
    bitbucket: %r{\Ahttps?://bitbucket\.org/([^/]+)/([^/]+)/?.*},
    forgejo:   %r{\Ahttps?://codeberg\.org/([^/]+)/([^/]+)/?.*},
  }.freeze, T::Hash[Symbol, Regexp])
  NEW_DOMAIN_THRESHOLD_DAYS = 30
  GIT_FORGE_DOMAINS = %w[
    bitbucket.org
    codeberg.org
    github.com
    github.io
    gitlab.com
    gitlab.io
    sr.ht
  ].freeze
  WHOIS_TIMEOUT_SECONDS = 5
  WHOIS_CREATION_DATE_REGEX = /^\s*(?:creation\s+date|created(?:\s+on)?|registered(?:\s+on)?|
                                registration\s+(?:date|time))\s*:\s*(.+)/ix
  # RDAP is the IETF successor to WHOIS: ICANN requires every gTLD registry to serve it
  # and IANA's bootstrap file lists the server for each TLD (gTLD or ccTLD) that does.
  RDAP_BOOTSTRAP_URL = "https://data.iana.org/rdap/dns.json"
  RDAP_TIMEOUT_SECONDS = 10
  RdapServices = T.type_alias { T::Array[[T::Array[String], T::Array[String]]] }
  @rdap_services = T.let(nil, T.nilable(RdapServices))

  class << self
    sig {
      params(pull_request_commit_email_domains: T.nilable(T::Array[String]))
        .returns(T.nilable(T::Array[String]))
    }
    attr_writer :pull_request_commit_email_domains

    sig { params(rdap_services: T.nilable(RdapServices)).returns(T.nilable(RdapServices)) }
    attr_writer :rdap_services
  end

  sig { params(product: String, cycle: String).returns(T.nilable(T::Hash[String, T.untyped])) }
  def self.eol_data(product, cycle)
    @eol_data ||= T.let({}, T.nilable(T::Hash[String, T.untyped]))
    key = "#{product}/#{cycle}"
    return @eol_data[key] if @eol_data.key?(key)

    result = Utils::Curl.curl_output(
      "--location",
      "https://endoflife.date/api/v1/products/#{product}/releases/#{cycle}",
    )
    return unless result.status.success?

    @eol_data[key] = begin
      JSON.parse(result.stdout)
    rescue JSON::ParserError
      nil
    end
  end

  sig { params(user: String, repo: String, self_submission: T::Boolean).returns(T.nilable(String)) }
  def self.bitbucket(user, repo, self_submission: false)
    api_url = "https://api.bitbucket.org/2.0/repositories/#{user}/#{repo}"
    result = Utils::Curl.curl_output("--request", "GET", api_url)
    return unless result.status.success?

    metadata = JSON.parse(result.stdout)
    return if metadata.nil?

    return "Uses deprecated Mercurial support in Bitbucket" if metadata["scm"] == "hg"

    return "Bitbucket fork (not canonical repository)" unless metadata["parent"].nil?

    age_days = (Date.today - Date.parse(metadata["created_on"])).to_i
    return "Bitbucket repository too new (#{age_days} days old, 30 days required)" if age_days < 30

    forks_result = Utils::Curl.curl_output("--request", "GET", "#{api_url}/forks")
    return unless forks_result.status.success?

    watcher_result = Utils::Curl.curl_output("--request", "GET", "#{api_url}/watchers")
    return unless watcher_result.status.success?

    forks_metadata = JSON.parse(forks_result.stdout)
    return if forks_metadata.nil?

    watcher_metadata = JSON.parse(watcher_result.stdout)
    return if watcher_metadata.nil?

    notability_thresholds = notability_thresholds_for(BITBUCKET_NOTABILITY_THRESHOLDS, self_submission)
    return if forks_metadata["size"] >= notability_thresholds.fetch(:forks) ||
              watcher_metadata["size"] >= notability_thresholds.fetch(:watchers)

    notability_prefix = if self_submission
      "Self-submitted Bitbucket repository not notable enough"
    else
      "Bitbucket repository not notable enough"
    end
    "#{notability_prefix} (<#{notability_thresholds.fetch(:forks)} forks and " \
      "<#{notability_thresholds.fetch(:watchers)} watchers)"
  end

  sig { params(formula_or_cask: T.any(Formula, Cask::Cask)).returns(T.nilable(String)) }
  def self.livecheck_required_problem(formula_or_cask)
    reason = if formula_or_cask.livecheck.skip?
      "uses `skip` in its `livecheck` block"
    elsif !formula_or_cask.livecheck_defined? &&
          Homebrew::Livecheck.checkable_urls(formula_or_cask).none? { |url| Homebrew::Livecheck::Strategy.from_url(url).any? }
      "has no URL that `livecheck` can check without a `livecheck` block"
    end
    return if reason.nil?

    noun, nouns = formula_or_cask.is_a?(Formula) ? %w[formula formulae] : %w[cask casks]
    "New #{nouns} must have a working `livecheck` block but this #{noun} #{reason}. " \
      "See #{Formatter.url("https://docs.brew.sh/Brew-Livecheck")}"
  end

  sig { params(formula_or_cask: T.any(Formula, Cask::Cask)).returns(T.nilable(String)) }
  def self.check_deprecate_disable_reason(formula_or_cask)
    reasons = if formula_or_cask.is_a?(Formula)
      DeprecateDisable::FORMULA_DEPRECATE_DISABLE_REASONS
    else
      DeprecateDisable::CASK_DEPRECATE_DISABLE_REASONS
    end

    invalid_reason = [formula_or_cask.deprecate_args, formula_or_cask.disable_args].filter_map do |args|
      reason = args&.fetch(:because)
      reason if reason.is_a?(Symbol) && reasons.exclude?(reason)
    end.first
    return if invalid_reason.nil?

    "#{invalid_reason} is not a valid deprecate! or disable! reason"
  end
end
