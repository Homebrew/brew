# typed: strict
# frozen_string_literal: true

module SharedAudits
  sig { params(browsed: T.nilable(Date)).returns(T::Boolean) }
  def self.homepage_browsed_recently?(browsed)
    return false unless browsed

    today = Date.today
    browsed <= today && browsed.next_year > today
  end

  sig { params(homepage: String).returns(T.nilable(String)) }
  def self.new_domain_problem(homepage)
    domain = url_domain(homepage)
    return if domain.nil? || git_forge_domain?(domain)

    registered_domain, registered_on = rdap_registration(domain)

    registered_on ||= whois_registration_date(domain)
    return if registered_on.nil?
    return if (Date.today - registered_on) >= NEW_DOMAIN_THRESHOLD_DAYS

    "`homepage` domain `#{registered_domain}` was registered on #{registered_on}: " \
      "homepages should exist for at least #{NEW_DOMAIN_THRESHOLD_DAYS} days before inclusion"
  end

  sig { params(domain: String).returns([String, T.nilable(Date)]) }
  private_class_method def self.rdap_registration(domain)
    registered_domain = domain
    registered_on = T.let(nil, T.nilable(Date))
    tld = domain.split(".").last
    rdap_urls = rdap_services.find { |tlds, _| tlds.include?(tld) }&.fetch(1)
    if rdap_urls.present?
      rdap_base_url = (rdap_urls.find { |url| url.start_with?("https://") } || rdap_urls.fetch(0)).delete_suffix("/")
      # Registries answer 4xx for subdomains, so walk up to the registered domain.
      labels = domain.split(".")
      while labels.length >= 2
        candidate = labels.join(".")
        result = Utils::Curl.curl_output(
          "--include", "--location", "#{rdap_base_url}/domain/#{candidate}",
          header: "Accept: application/rdap+json", max_time: RDAP_TIMEOUT_SECONDS
        )
        break unless result.status.success?

        parsed = Utils::Curl.parse_curl_output(result.stdout)
        status_code = parsed.fetch(:responses).last&.fetch(:status_code).to_i
        if (400..499).cover?(status_code)
          labels.shift
          next
        end
        break if status_code != 200

        registered_on = registration_date(parsed.fetch(:body))
        registered_domain = candidate unless registered_on.nil?
        break
      end
    end
    [registered_domain, registered_on]
  end

  sig { returns(RdapServices) }
  private_class_method def self.rdap_services
    @rdap_services ||= begin
      result = Utils::Curl.curl_output(RDAP_BOOTSTRAP_URL, max_time: RDAP_TIMEOUT_SECONDS)
      (JSON.parse(result.stdout).fetch("services") if result.status.success?) || []
    rescue JSON::ParserError, KeyError, TypeError
      []
    end
  end

  sig { params(body: String).returns(T.nilable(Date)) }
  private_class_method def self.registration_date(body)
    events = JSON.parse(body).fetch("events", [])
    registration = events.find { |event| event["eventAction"] == "registration" }
    Date.parse(registration.fetch("eventDate")) unless registration.nil?
  rescue JSON::ParserError, KeyError, TypeError, Date::Error
    nil
  end

  sig { params(domain: String).returns(T.nilable(Date)) }
  def self.whois_registration_date(domain)
    return unless which("whois")

    whois = SystemCommand.run("whois", args: [domain], print_stderr: false, timeout: WHOIS_TIMEOUT_SECONDS)
    return unless whois.status.success?

    lines = whois.stdout.scrub.lines
    # `whois` may print the IANA record for the TLD (whose creation date is always ancient)
    # before following its referral to the registry, so only look after the referral marker:
    # `# whois.nic.sh` on macOS, `Found a referral to whois.nic.sh.` on Linux.
    if lines.first&.start_with?("% IANA WHOIS server")
      referral_index = lines.index { |line| line.start_with?("# whois.", "Found a referral to ") }
      return unless referral_index

      lines = lines.drop(referral_index + 1)
    end

    lines.each do |line|
      value = line[WHOIS_CREATION_DATE_REGEX, 1]
      next if value.nil?

      return Date.parse(value)
    rescue Date::Error
      nil
    end
    nil
  rescue Timeout::Error
    nil
  end
  private_class_method :whois_registration_date

  sig { params(url: String).returns(T.nilable(String)) }
  private_class_method def self.url_domain(url)
    host = begin
      URI(url).host
    rescue URI::InvalidURIError
      nil
    end
    host.downcase.delete_prefix("www.") if host.present?
  end

  sig { params(domain: String).returns(T::Boolean) }
  private_class_method def self.git_forge_domain?(domain)
    GIT_FORGE_DOMAINS.any? { |forge| domain_or_subdomain?(domain, forge) }
  end

  sig { params(domain: String, parent: String).returns(T::Boolean) }
  private_class_method def self.domain_or_subdomain?(domain, parent)
    domain == parent || domain.end_with?(".#{parent}")
  end
end
