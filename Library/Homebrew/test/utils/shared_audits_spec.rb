# typed: true
# frozen_string_literal: true

require "utils/shared_audits"
require "utils/curl"

RSpec.describe SharedAudits do
  let(:eol_json_text) do
    <<~JSON
      {
        "schema_version" : "1.0.0",
        "generated_at": "2025-01-02T01:23:45+00:00",
        "result": {
          "name": "1.2",
          "codename": null,
          "label": "1.2",
          "releaseDate": "2024-01-01",
          "isLts": false,
          "ltsFrom": null,
          "isEol": true,
          "eolFrom": "2025-01-01",
          "isMaintained": false,
          "latest": {
            "name": "1.0.0",
            "date": "2024-01-01",
            "link": "https://example.com/1.0.0"
          }
        }
      }
    JSON
  end

  # Forge data is memoised for the life of the process, so every example needs its own repository.
  sig { returns(String) }
  let(:repo) { "repo-#{SecureRandom.hex(8)}" }

  def command_result(stdout, success: true)
    status = instance_double(Process::Status, success?: success)
    instance_double(SystemCommand::Result, stdout:, status:)
  end

  def mock_curl_output(stdout: "", success: true)
    allow(Utils::Curl).to receive(:curl_output).and_return command_result(stdout, success:)
  end

  def testball(audit_exceptions = {})
    f = formula("testball", url: "https://brew.sh/testball-1.0.tar.gz")
    allow(f.tap).to receive(:audit_exceptions).and_return(audit_exceptions)
    f
  end

  def testcask(audit_exceptions = {})
    tap = CoreCaskTap.instance
    allow(tap).to receive(:audit_exceptions).and_return(audit_exceptions)
    Cask::Cask.new("testcask", tap:) { version "1.0" }
  end

  def github_ip_allow_list_error
    GitHub::API::AuthenticationFailedError.new(
      :none,
      "Although you appear to have the correct authorization credentials, the `Homebrew` organization has " \
      "an IP allow list enabled, and your IP address is not permitted to access this resource.",
    )
  end

  describe "::homepage_browsed_recently?" do
    before { allow(Date).to receive(:today).and_return(Date.new(2026, 7, 26)) }

    it "returns true for a date less than a year ago" do
      expect(described_class.homepage_browsed_recently?(Date.new(2025, 7, 27))).to be(true)
    end

    it "returns false for a date a year ago" do
      expect(described_class.homepage_browsed_recently?(Date.new(2025, 7, 26))).to be(false)
    end

    it "returns false for a future date" do
      expect(described_class.homepage_browsed_recently?(Date.new(2026, 7, 27))).to be(false)
    end

    it "returns false without a date" do
      expect(described_class.homepage_browsed_recently?(nil)).to be(false)
    end
  end

  describe "::eol_data" do
    it "returns a parsed JSON object if the product is found", :aggregate_failures do
      mock_curl_output stdout: eol_json_text
      expect(described_class.eol_data("product", "cycle")&.dig("result", "isEol")).to be(true)
      expect(described_class.eol_data("product", "cycle")&.dig("result", "eolFrom")).to eq("2025-01-01")
    end

    it "returns nil if the product is not found" do
      mock_curl_output stdout: "<html></html>"
      expect(described_class.eol_data("none", "cycle")).to be_nil
    end

    it "returns nil if api call fails" do
      mock_curl_output success: false
      expect(described_class.eol_data("", "")).to be_nil
    end
  end

  describe "::bitbucket" do
    let(:api_url) { "https://api.bitbucket.org/2.0/repositories/user/repo" }
    let(:repository) { { "scm" => "git", "parent" => nil, "created_on" => "2026-06-26T00:00:00Z" } }

    before { allow(Date).to receive(:today).and_return(Date.new(2026, 7, 26)) }

    # Stubs the three Bitbucket API requests; a nil response is a failed request.
    def mock_bitbucket(repository, forks: { "size" => 0 }, watchers: { "size" => 75 })
      { "" => repository, "/forks" => forks, "/watchers" => watchers }.each do |path, response|
        allow(Utils::Curl).to receive(:curl_output)
          .with("--request", "GET", "#{api_url}#{path}")
          .and_return(command_result(response.to_json, success: !response.nil?))
      end
    end

    it "accepts repositories with enough watchers that are at least 30 days old" do
      mock_bitbucket repository

      expect(described_class.bitbucket("user", "repo")).to be_nil
    end

    it "returns nil when the repository cannot be fetched" do
      mock_bitbucket nil

      expect(described_class.bitbucket("user", "repo")).to be_nil
    end

    it "reports Mercurial repositories" do
      mock_bitbucket repository.merge("scm" => "hg")

      expect(described_class.bitbucket("user", "repo")).to eq("Uses deprecated Mercurial support in Bitbucket")
    end

    it "reports forks" do
      mock_bitbucket repository.merge("parent" => { "full_name" => "upstream/repo" })

      expect(described_class.bitbucket("user", "repo")).to eq("Bitbucket fork (not canonical repository)")
    end

    it "reports repositories that are less than 30 days old" do
      mock_bitbucket repository.merge("created_on" => "2026-06-27T00:00:00Z")

      expect(described_class.bitbucket("user", "repo"))
        .to eq("Bitbucket repository too new (29 days old, 30 days required)")
    end

    it "returns nil when the forks or watchers cannot be fetched", :aggregate_failures do
      mock_bitbucket repository, forks: nil, watchers: { "size" => 0 }
      expect(described_class.bitbucket("user", "repo")).to be_nil

      mock_bitbucket repository, watchers: nil
      expect(described_class.bitbucket("user", "repo")).to be_nil
    end

    it "reports repositories below every notability threshold" do
      mock_bitbucket repository, watchers: { "size" => 74 }

      expect(described_class.bitbucket("user", "repo"))
        .to eq("Bitbucket repository not notable enough (<30 forks and <75 watchers)")
    end

    it "triples the notability thresholds for self-submissions" do
      mock_bitbucket repository

      expect(described_class.bitbucket("user", "repo", self_submission: true))
        .to eq("Self-submitted Bitbucket repository not notable enough (<90 forks and <225 watchers)")
    end
  end

  describe "::new_domain_problem" do
    let(:rdap_bootstrap) { { "services" => [[["dev"], ["https://rdap.example/"]]] } }
    let(:rdap_registration) do
      { "events" => [{ "eventAction" => "registration", "eventDate" => "2026-07-01T15:50:45Z" }] }
    end
    let(:whois_output) do
      <<~WHOIS
        % IANA WHOIS server
        domain:       SH
        created:      1997-09-23

        # whois.nic.sh
        Domain Name: brew.sh
        Creation Date: 2026-07-01T15:50:45Z
      WHOIS
    end

    before do
      allow(Date).to receive(:today).and_return(Date.new(2026, 7, 26))
      allow(described_class).to receive(:which).with("whois").and_return(Pathname("/usr/bin/whois"))
      described_class.rdap_services = nil
      mock_rdap
    end

    def mock_rdap(responses = {})
      allow(Utils::Curl).to receive(:curl_output) do |*args, **_options|
        url = args.fetch(-1)
        if url == SharedAudits::RDAP_BOOTSTRAP_URL
          command_result(rdap_bootstrap.to_json)
        else
          status, body = responses.fetch(url.delete_prefix("https://rdap.example/domain/"), [404, {}])
          command_result("HTTP/2 #{status}\r\ncontent-type: application/rdap+json\r\n\r\n#{body.to_json}")
        end
      end
    end

    def mock_whois(stdout:, success: true)
      allow(SystemCommand).to receive(:run).and_return(command_result(stdout, success:))
    end

    it "reports domains registered less than 30 days ago according to RDAP" do
      mock_rdap "brew.dev" => [200, rdap_registration]

      expect(described_class.new_domain_problem("https://www.brew.dev/foo"))
        .to include("`homepage` domain `brew.dev` was registered on 2026-07-01")
    end

    it "ignores domains registered at least 30 days ago according to RDAP" do
      rdap_registration["events"].first["eventDate"] = "2026-06-26T15:50:45Z"
      mock_rdap "brew.dev" => [200, rdap_registration]

      expect(described_class.new_domain_problem("https://brew.dev")).to be_nil
    end

    it "walks up from a subdomain to the registered domain" do
      mock_rdap "docs.brew.dev" => [400, {}], "brew.dev" => [200, rdap_registration]

      expect(described_class.new_domain_problem("https://docs.brew.dev"))
        .to include("`homepage` domain `brew.dev` was registered on 2026-07-01")
    end

    it "falls back to `whois` when the registry publishes no registration date over RDAP" do
      mock_rdap "brew.dev" => [200, { "events" => [{ "eventAction" => "last changed" }] }]
      mock_whois stdout: whois_output

      expect(described_class.new_domain_problem("https://brew.dev"))
        .to include("`homepage` domain `brew.dev` was registered on 2026-07-01")
    end

    it "falls back to `whois` when the RDAP server fails" do
      mock_rdap "brew.dev" => [503, {}]
      mock_whois stdout: whois_output

      expect(described_class.new_domain_problem("https://brew.dev"))
        .to include("`homepage` domain `brew.dev` was registered on 2026-07-01")
    end

    it "ignores domains neither the RDAP server nor `whois` knows" do
      mock_whois stdout: "No match for domain \"BREW.DEV\".\n"

      expect(described_class.new_domain_problem("https://brew.dev")).to be_nil
    end

    it "falls back to `whois` when the RDAP bootstrap cannot be fetched" do
      mock_curl_output success: false
      mock_whois stdout: whois_output

      expect(described_class.new_domain_problem("https://brew.dev"))
        .to include("`homepage` domain `brew.dev` was registered on 2026-07-01")
    end

    it "falls back to `whois` when the RDAP bootstrap is not JSON" do
      mock_curl_output stdout: "<html></html>"
      mock_whois stdout: whois_output

      expect(described_class.new_domain_problem("https://brew.dev"))
        .to include("`homepage` domain `brew.dev` was registered on 2026-07-01")
    end

    it "falls back to `whois` when the RDAP registration date cannot be parsed" do
      rdap_registration["events"].first["eventDate"] = "unknown"
      mock_rdap "brew.dev" => [200, rdap_registration]
      mock_whois stdout: whois_output

      expect(described_class.new_domain_problem("https://brew.dev"))
        .to include("`homepage` domain `brew.dev` was registered on 2026-07-01")
    end

    it "reports domains registered less than 30 days ago according to `whois`" do
      mock_whois stdout: whois_output

      expect(described_class.new_domain_problem("https://www.brew.sh/foo"))
        .to include("`homepage` domain `brew.sh` was registered on 2026-07-01")
    end

    it "ignores domains registered at least 30 days ago according to `whois`" do
      mock_whois stdout: whois_output.sub("2026-07-01T15:50:45Z", "2026-06-26T15:50:45Z")

      expect(described_class.new_domain_problem("https://brew.sh")).to be_nil
    end

    it "reports domains registered less than 30 days ago according to Linux `whois`" do
      mock_whois stdout: whois_output.sub("# whois.nic.sh", "Found a referral to whois.nic.sh.")

      expect(described_class.new_domain_problem("https://brew.sh"))
        .to include("`homepage` domain `brew.sh` was registered on 2026-07-01")
    end

    it "parses `whois` registration dates that start with a weekday" do
      mock_whois stdout: whois_output.sub("Creation Date: 2026-07-01T15:50:45Z", "Registered:\tWed Jul 1 2026")

      expect(described_class.new_domain_problem("https://brew.sh"))
        .to include("`homepage` domain `brew.sh` was registered on 2026-07-01")
    end

    it "ignores the IANA record for the TLD when the registry publishes no date" do
      whois_header = whois_output.lines.take(5).join
      mock_whois stdout: "#{whois_header}Domain: brew.sh\nStatus: connect\n"

      expect(described_class.new_domain_problem("https://brew.sh")).to be_nil
    end

    it "ignores the IANA record for the TLD when `whois` follows no referral" do
      mock_whois stdout: "% IANA WHOIS server\ndomain:       SH\ncreated:      2026-07-01\n"

      expect(described_class.new_domain_problem("https://brew.sh")).to be_nil
    end

    it "skips `whois` creation dates that cannot be parsed" do
      mock_whois stdout: "Creation Date: unknown\nCreated: 2026-07-01\n"

      expect(described_class.new_domain_problem("https://brew.sh"))
        .to include("`homepage` domain `brew.sh` was registered on 2026-07-01")
    end

    it "tolerates invalid UTF-8 in `whois` output" do
      mock_whois stdout: "#{whois_output}Registrant: \xFF\n"

      expect(described_class.new_domain_problem("https://brew.sh"))
        .to include("`homepage` domain `brew.sh` was registered on 2026-07-01")
    end

    it "ignores domains with no parseable creation date" do
      mock_whois stdout: "No match for domain \"NOPE.INVALID\".\n"

      expect(described_class.new_domain_problem("https://nope.invalid")).to be_nil
    end

    it "ignores domains when `whois` fails" do
      mock_whois stdout: "", success: false

      expect(described_class.new_domain_problem("https://fails.example")).to be_nil
    end

    it "ignores domains when `whois` times out" do
      allow(SystemCommand).to receive(:run).and_raise(Timeout::Error)

      expect(described_class.new_domain_problem("https://slow.example")).to be_nil
    end

    it "ignores domains when `whois` is unavailable" do
      allow(described_class).to receive(:which).with("whois").and_return(nil)

      expect(described_class.new_domain_problem("https://missing.example")).to be_nil
    end

    it "ignores unparseable homepages" do
      expect(described_class.new_domain_problem("not a url")).to be_nil
    end

    test_each(%w[
      https://github.com/foo/bar
      https://gitlab.com/foo/bar
      https://bitbucket.org/foo/bar
      https://codeberg.org/foo/bar
      https://foo.github.io/bar
      https://sr.ht/~foo/bar
    ]) do |homepage|
      it "does not look up the git forge homepage #{homepage}" do
        aggregate_failures do
          expect(Utils::Curl).not_to receive(:curl_output)
          expect(SystemCommand).not_to receive(:run)
          expect(described_class.new_domain_problem(homepage)).to be_nil
        end
      end
    end
  end

  describe "::pull_request_commit_email_domains" do
    let(:commits_url) { "https://api.github.com/repos/Homebrew/homebrew-cask/pulls/1/commits" }

    before { described_class.pull_request_commit_email_domains = nil }
    after { described_class.pull_request_commit_email_domains = nil }

    it "returns the email domains of the pull request's commit authors" do
      event_path = mktmpdir/"event.json"
      event_path.write(JSON.generate({ pull_request: { commits_url: } }))
      ENV["GITHUB_EVENT_PATH"] = event_path.to_s
      first_page = [{ "commit" => { "author" => { "email" => "Jo@Acme.io" } } }]
      second_page = [{ "commit" => { "author" => { "email" => "x@brew.sh" } } }]
      allow(GitHub::API).to receive(:paginate_rest).with(commits_url)
                                                   .and_yield(first_page, 1)
                                                   .and_yield(second_page, 2)

      expect(described_class.pull_request_commit_email_domains).to eq(["acme.io", "brew.sh"])
    end

    it "returns no domains outside a pull request" do
      ENV.delete("GITHUB_EVENT_PATH")

      expect(described_class.pull_request_commit_email_domains).to be_empty
    end

    it "returns no domains when the commits cannot be fetched" do
      event_path = mktmpdir/"event.json"
      event_path.write(JSON.generate({ pull_request: { commits_url: } }))
      ENV["GITHUB_EVENT_PATH"] = event_path.to_s
      allow(GitHub::API).to receive(:paginate_rest).with(commits_url).and_raise(GitHub::API::Error)

      expect(described_class.pull_request_commit_email_domains).to be_empty
    end

    it "returns no domains when the event payload cannot be read" do
      ENV["GITHUB_EVENT_PATH"] = (mktmpdir/"missing.json").to_s

      expect(described_class.pull_request_commit_email_domains).to be_empty
    end
  end

  describe "::self_submission?" do
    it "matches the submitter to the repository owner whatever their case" do
      expect(described_class.self_submission?("Acme", "acme")).to be(true)
    end

    it "does not match another repository owner" do
      expect(described_class.self_submission?("acme", "acme-corp")).to be(false)
    end

    it "does not match without a submitter or repository owner", :aggregate_failures do
      expect(described_class.self_submission?(nil, "acme")).to be(false)
      expect(described_class.self_submission?("acme", "")).to be(false)
    end
  end

  describe "::pull_request_author" do
    it "reads the author from the GitHub event only once", :aggregate_failures, :integration_test do
      event_path = mktmpdir/"event.json"
      event_path.write(JSON.generate(pull_request: { user: { login: "alice" } }))

      stdout, = ruby_script(TEST_FIXTURE_DIR/"scripts/memoised_module_method.rb",
                            "SharedAudits.pull_request_author", event_path.to_s,
                            env: { "HOMEBREW_TEST_TMPDIR" => TEST_TMPDIR, "GITHUB_EVENT_PATH" => event_path.to_s })

      expect(JSON.parse(stdout)).to eq(["alice", "alice"])
      expect(event_path).not_to exist
    end
  end

  describe "::self_submission_for_repo_owner?" do
    # The answer for each repository owner is memoised for the life of the process.
    let(:repo_owner) { "owner-#{SecureRandom.hex(8)}" }

    it "matches the pull request author to the repository owner whatever their case" do
      allow(described_class).to receive(:pull_request_author).and_return(repo_owner.upcase)

      expect(described_class.self_submission_for_repo_owner?(repo_owner)).to be(true)
    end

    it "does not match another repository owner" do
      allow(described_class).to receive(:pull_request_author).and_return("someone-else")

      expect(described_class.self_submission_for_repo_owner?(repo_owner)).to be(false)
    end

    it "does not match without a pull request author" do
      allow(described_class).to receive(:pull_request_author).and_return(nil)

      expect(described_class.self_submission_for_repo_owner?(repo_owner)).to be(false)
    end

    it "does not match a blank repository owner" do
      expect(described_class.self_submission_for_repo_owner?("")).to be(false)
    end
  end

  describe "::commit_email_domain_match" do
    before { allow(described_class).to receive(:pull_request_commit_email_domains).and_return(["acme.io"]) }

    it "returns the stanza and domain at a commit author's email domain" do
      expect(described_class.commit_email_domain_match({ homepage: "https://www.acme.io/app" }))
        .to eq([:homepage, "acme.io"])
    end

    it "matches a subdomain of a commit author's email domain" do
      urls = { homepage: "https://acmeapp.com", url: "https://dl.acme.io/app.dmg" }

      expect(described_class.commit_email_domain_match(urls)).to eq([:url, "dl.acme.io"])
    end

    it "ignores other domains" do
      expect(described_class.commit_email_domain_match({ homepage: "https://notacme.io" })).to be_nil
    end

    it "ignores git forge domains" do
      allow(described_class).to receive(:pull_request_commit_email_domains).and_return(["github.com"])

      expect(described_class.commit_email_domain_match({ homepage: "https://github.com/acme/app" })).to be_nil
    end
  end

  describe "::self_submission_problem" do
    before { allow(described_class).to receive(:pull_request_commit_email_domains).and_return(["acme.io"]) }

    it "reports self-submissions without a repository to assess" do
      urls = { homepage: "https://acmeapp.com", url: "https://dl.acme.io/app.dmg" }

      expect(described_class.self_submission_problem(urls)).to include("matches the `url` domain `dl.acme.io`")
    end

    it "reports self-submissions whose git forge pages have no repository to assess" do
      urls = { homepage: "https://acme.github.io", url: "https://acme.io/app.dmg" }

      expect(described_class.self_submission_problem(urls)).to include("matches the `url` domain `acme.io`")
    end

    it "ignores git forge URLs embedded in other URLs" do
      urls = { homepage: "https://acme.io", url: "https://dl.acme.io/app.dmg?source=https://github.com/acme/app" }

      expect(described_class.self_submission_problem(urls)).to include("matches the `homepage` domain `acme.io`")
    end

    it "leaves self-submissions with a repository to the notability audits" do
      urls = { homepage: "https://acme.io", url: "https://github.com/acme/app/releases/download/v1.0/app.dmg" }

      expect(described_class.self_submission_problem(urls)).to be_nil
    end
  end

  describe "::livecheck_required_problem" do
    it "reports a `livecheck` block that uses `skip`" do
      cask = Cask::Cask.new("livecheck-skip") do
        url "https://github.com/acme/app/releases/download/1.0/app.dmg"
        livecheck do
          skip "No version information available"
        end
      end

      expect(described_class.livecheck_required_problem(cask)).to include("uses `skip` in its `livecheck` block")
    end

    it "reports URLs without a default `livecheck` strategy" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        homepage "https://brew.sh"
        url "https://brew.sh/foo-1.0.tar.gz"
      end

      expect(described_class.livecheck_required_problem(f)).to include("New formulae must have a working `livecheck`")
    end

    it "accepts URLs with a default `livecheck` strategy" do
      cask = Cask::Cask.new("livecheck-default") do
        url "https://github.com/acme/app/releases/download/1.0/app.dmg"
        homepage "https://acme.io"
      end

      expect(described_class.livecheck_required_problem(cask)).to be_nil
    end

    it "accepts a `livecheck` block that does not use `skip`" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        homepage "https://brew.sh"
        url "https://brew.sh/foo-1.0.tar.gz"

        livecheck do
          url :homepage
          regex(/foo[._-]v?(\d+(?:\.\d+)+)\.t/i)
        end
      end

      expect(described_class.livecheck_required_problem(f)).to be_nil
    end
  end

  describe "::github_repo_data" do
    let(:repository_url) { URI("https://api.github.com/repos/Homebrew/#{repo}") }

    it "returns the repository's metadata and fetches it only once", :aggregate_failures do
      metadata = { "archived" => true }
      expect(GitHub::API).to receive(:open_rest).with(repository_url).once.and_return(metadata)

      expect(described_class.github_repo_data("Homebrew", repo)).to eq(metadata)
      expect(described_class.github_repo_data("Homebrew", repo)).to eq(metadata)
    end

    it "returns nil for a repository that does not exist" do
      allow(GitHub::API).to receive(:open_rest).with(repository_url)
                                               .and_raise(GitHub::API::HTTPNotFoundError, "Not Found")

      expect(described_class.github_repo_data("Homebrew", repo)).to be_nil
    end

    it "returns nil when the organisation's IP allow list blocks the request" do
      allow(GitHub::API).to receive(:open_rest).with(repository_url).and_raise(github_ip_allow_list_error)

      expect(described_class.github_repo_data("Homebrew", repo)).to be_nil
    end

    it "raises other authentication failures" do
      error = GitHub::API::AuthenticationFailedError.new(:none, "Bad credentials")
      allow(GitHub::API).to receive(:open_rest).with(repository_url).and_raise(error)

      expect { described_class.github_repo_data("Homebrew", repo) }
        .to raise_error(GitHub::API::AuthenticationFailedError, /Bad credentials/)
    end
  end

  describe "::github_release" do
    let(:release_url) { "https://api.github.com/repos/Homebrew/#{repo}/releases/tags/v1.0" }

    def mock_github_release(release)
      allow(GitHub::API).to receive(:open_rest).with(release_url).and_return(release)
    end

    it "returns nil for a tag without a release" do
      allow(GitHub::API).to receive(:open_rest).with(release_url)
                                               .and_raise(GitHub::API::HTTPNotFoundError, "Not Found")

      expect(described_class.github_release("Homebrew", repo, "v1.0", formula: testball)).to be_nil
    end

    it "returns nil when the organisation's IP allow list blocks the request" do
      allow(GitHub::API).to receive(:open_rest).with(release_url).and_raise(github_ip_allow_list_error)

      expect(described_class.github_release("Homebrew", repo, "v1.0", formula: testball)).to be_nil
    end

    it "raises other authentication failures" do
      error = GitHub::API::AuthenticationFailedError.new(:none, "Bad credentials")
      allow(GitHub::API).to receive(:open_rest).with(release_url).and_raise(error)

      expect { described_class.github_release("Homebrew", repo, "v1.0", formula: testball) }
        .to raise_error(GitHub::API::AuthenticationFailedError, /Bad credentials/)
    end

    it "accepts a published release" do
      mock_github_release({ "prerelease" => false, "draft" => false })

      expect(described_class.github_release("Homebrew", repo, "v1.0", formula: testball)).to be_nil
    end

    it "reports a pre-release" do
      mock_github_release({ "prerelease" => true })

      expect(described_class.github_release("Homebrew", repo, "v1.0", formula: testball))
        .to eq("v1.0 is a GitHub pre-release.")
    end

    it "accepts a pre-release that the allowlist permits for the formula's version" do
      mock_github_release({ "prerelease" => true })
      formula = testball(github_prerelease_allowlist: { "testball" => "1.0" })

      expect(described_class.github_release("Homebrew", repo, "v1.0", formula:)).to be_nil
    end

    it "reports a pre-release that the allowlist permits for another version of the cask" do
      mock_github_release({ "prerelease" => true })
      cask = testcask(github_prerelease_allowlist: { "testcask" => "0.9" })

      expect(described_class.github_release("Homebrew", repo, "v1.0", cask:)).to eq("v1.0 is a GitHub pre-release.")
    end

    it "reports a published release when the allowlist expects a pre-release" do
      mock_github_release({ "prerelease" => false })
      formula = testball(github_prerelease_allowlist: { "testball" => "all" })

      expect(described_class.github_release("Homebrew", repo, "v1.0", formula:))
        .to eq("v1.0 is not a GitHub pre-release but 'testball' is in the GitHub prerelease allowlist.")
    end

    it "reports a draft" do
      mock_github_release({ "prerelease" => false, "draft" => true })

      expect(described_class.github_release("Homebrew", repo, "v1.0", formula: testball))
        .to eq("v1.0 is a GitHub draft.")
    end
  end

  describe "::github" do
    let(:repository) do
      { "fork" => false, "forks_count" => 0, "subscribers_count" => 0, "stargazers_count" => 75,
        "created_at" => "2026-06-26T00:00:00Z" }
    end

    before { allow(Date).to receive(:today).and_return(Date.new(2026, 7, 26)) }

    def github_problem(repository, self_submission: false)
      allow(GitHub::API).to receive(:open_rest).and_return(repository)
      described_class.github("Homebrew", repo, self_submission:)
    end

    it "accepts notable repositories that are at least 30 days old" do
      expect(github_problem(repository)).to be_nil
    end

    it "returns nil for a repository that does not exist" do
      allow(GitHub::API).to receive(:open_rest).and_raise(GitHub::API::HTTPNotFoundError, "Not Found")

      expect(described_class.github("Homebrew", repo)).to be_nil
    end

    it "reports forks" do
      expect(github_problem(repository.merge("fork" => true))).to eq("GitHub fork (not canonical repository)")
    end

    it "reports repositories below every notability threshold" do
      expect(github_problem(repository.merge("stargazers_count" => 74)))
        .to eq("GitHub repository not notable enough (<30 forks, <30 watchers and <75 stars)")
    end

    it "triples the notability thresholds for self-submissions" do
      expect(github_problem(repository, self_submission: true))
        .to eq("Self-submitted GitHub repository not notable enough (<90 forks, <90 watchers and <225 stars)")
    end

    it "reports notable repositories that are less than 30 days old" do
      expect(github_problem(repository.merge("created_at" => "2026-06-27T00:00:00Z")))
        .to eq("GitHub repository too new (29 days old, 30 days required)")
    end
  end

  describe "::github_tag_from_url" do
    it "finds tags in archive urls" do
      url = "https://github.com/a/b/archive/refs/tags/v1.2.3.tar.gz"
      expect(described_class.github_tag_from_url(url)).to eq("v1.2.3")
    end

    it "finds tags in release urls" do
      url = "https://github.com/a/b/releases/download/1.2.3/b-1.2.3.tar.bz2"
      expect(described_class.github_tag_from_url(url)).to eq("1.2.3")
    end

    it "finds tags with slashes" do
      url = "https://github.com/a/b/archive/refs/tags/c/d/e/f/g-v1.2.3.tar.gz"
      expect(described_class.github_tag_from_url(url)).to eq("c/d/e/f/g-v1.2.3")
    end

    it "finds tags in orgs/repos with special characters" do
      url = "https://github.com/a-b/c-d_e.f/archive/refs/tags/2.5.tar.gz"
      expect(described_class.github_tag_from_url(url)).to eq("2.5")
    end
  end

  describe "::gitlab_repo_data" do
    it "returns the project's metadata and fetches it only once", :aggregate_failures do
      expect(Utils::Curl).to receive(:curl_output)
        .with("https://gitlab.com/api/v4/projects/user%2F#{repo}")
        .once
        .and_return(command_result('{"archived":true}'))

      expect(described_class.gitlab_repo_data("user", repo)).to eq({ "archived" => true })
      expect(described_class.gitlab_repo_data("user", repo)).to eq({ "archived" => true })
    end

    it "returns nil for a project that does not exist" do
      mock_curl_output stdout: '{"message":"404 Project Not Found"}'

      expect(described_class.gitlab_repo_data("user", repo)).to be_nil
    end

    it "returns nil when the request fails" do
      mock_curl_output success: false

      expect(described_class.gitlab_repo_data("user", repo)).to be_nil
    end
  end

  describe "::gitlab_release" do
    let(:upcoming_release) { { "released_at" => "2999-01-01T00:00:00Z" }.to_json }

    it "returns nil for a tag without a release" do
      mock_curl_output success: false

      expect(described_class.gitlab_release("user", repo, "v1.0", formula: testball)).to be_nil
    end

    it "accepts a release that is already out" do
      mock_curl_output stdout: { "released_at" => "2020-01-01T00:00:00Z" }.to_json

      expect(described_class.gitlab_release("user", repo, "v1.0", formula: testball)).to be_nil
    end

    it "reports an upcoming release as a pre-release" do
      mock_curl_output stdout: upcoming_release

      expect(described_class.gitlab_release("user", repo, "v1.0", formula: testball))
        .to eq("v1.0 is a GitLab pre-release.")
    end

    it "accepts an upcoming release that the allowlist permits for the formula's version" do
      mock_curl_output stdout: upcoming_release
      formula = testball(gitlab_prerelease_allowlist: { "testball" => "1.0" })

      expect(described_class.gitlab_release("user", repo, "v1.0", formula:)).to be_nil
    end

    it "reports an upcoming release that the allowlist permits for another version of the cask" do
      mock_curl_output stdout: upcoming_release
      cask = testcask(gitlab_prerelease_allowlist: { "testcask" => "0.9" })

      expect(described_class.gitlab_release("user", repo, "v1.0", cask:)).to eq("v1.0 is a GitLab pre-release.")
    end
  end

  describe "::gitlab" do
    let(:project) do
      { "fork" => false, "forks_count" => 0, "star_count" => 75, "created_at" => "2026-06-26T00:00:00Z" }
    end

    before { allow(Date).to receive(:today).and_return(Date.new(2026, 7, 26)) }

    def gitlab_problem(project, self_submission: false)
      mock_curl_output stdout: project.to_json
      described_class.gitlab("user", repo, self_submission:)
    end

    it "accepts notable projects that are at least 30 days old" do
      expect(gitlab_problem(project)).to be_nil
    end

    it "returns nil for a project that cannot be fetched" do
      mock_curl_output success: false

      expect(described_class.gitlab("user", repo)).to be_nil
    end

    it "reports forks" do
      expect(gitlab_problem(project.merge("fork" => true))).to eq("GitLab fork (not canonical repository)")
    end

    it "reports projects below every notability threshold" do
      expect(gitlab_problem(project.merge("star_count" => 74)))
        .to eq("GitLab repository not notable enough (<30 forks and <75 stars)")
    end

    it "triples the notability thresholds for self-submissions" do
      expect(gitlab_problem(project, self_submission: true))
        .to eq("Self-submitted GitLab repository not notable enough (<90 forks and <225 stars)")
    end

    it "reports notable projects that are less than 30 days old" do
      expect(gitlab_problem(project.merge("created_at" => "2026-06-27T00:00:00Z")))
        .to eq("GitLab repository too new (29 days old, 30 days required)")
    end
  end

  describe "::gitlab_tag_from_url" do
    it "doesn't find tags in invalid urls" do
      url = "https://gitlab.com/a/-/archive/v1.2.3/a-v1.2.3.tar.gz"
      expect(described_class.gitlab_tag_from_url(url)).to be_nil
    end

    it "finds tags in basic urls" do
      url = "https://gitlab.com/a/b/-/archive/v1.2.3/b-1.2.3.tar.gz"
      expect(described_class.gitlab_tag_from_url(url)).to eq("v1.2.3")
    end

    it "finds tags in urls with subgroups" do
      url = "https://gitlab.com/a/b/c/d/e/f/g/-/archive/2.5/g-2.5.tar.gz"
      expect(described_class.gitlab_tag_from_url(url)).to eq("2.5")
    end

    it "finds tags in urls with special characters" do
      url = "https://gitlab.com/a.b/c-d_e/-/archive/2.5/c-d_e-2.5.tar.gz"
      expect(described_class.gitlab_tag_from_url(url)).to eq("2.5")
    end
  end

  describe "::forgejo_repo_data" do
    it "returns the repository's metadata and fetches it only once", :aggregate_failures do
      expect(Utils::Curl).to receive(:curl_output)
        .with("https://codeberg.org/api/v1/repos/user/#{repo}", "--fail")
        .once
        .and_return(command_result('{"archived":true}'))

      expect(described_class.forgejo_repo_data("user", repo)).to eq({ "archived" => true })
      expect(described_class.forgejo_repo_data("user", repo)).to eq({ "archived" => true })
    end

    it "returns nil when the request fails" do
      mock_curl_output success: false

      expect(described_class.forgejo_repo_data("user", repo)).to be_nil
    end
  end

  describe "::forgejo_release" do
    let(:prerelease) { { "prerelease" => true }.to_json }

    it "returns nil for a tag without a release" do
      mock_curl_output success: false

      expect(described_class.forgejo_release("user", repo, "v1.0", formula: testball)).to be_nil
    end

    it "accepts a published release" do
      mock_curl_output stdout: { "prerelease" => false }.to_json

      expect(described_class.forgejo_release("user", repo, "v1.0", formula: testball)).to be_nil
    end

    it "reports a pre-release" do
      mock_curl_output stdout: prerelease

      expect(described_class.forgejo_release("user", repo, "v1.0", formula: testball))
        .to eq("v1.0 is a Forgejo pre-release.")
    end

    it "accepts a pre-release that the allowlist permits for the formula's version" do
      mock_curl_output stdout: prerelease
      formula = testball(forgejo_prerelease_allowlist: { "testball" => "1.0" })

      expect(described_class.forgejo_release("user", repo, "v1.0", formula:)).to be_nil
    end

    it "reports a pre-release that the allowlist permits for another version of the cask" do
      mock_curl_output stdout: prerelease
      cask = testcask(forgejo_prerelease_allowlist: { "testcask" => "0.9" })

      expect(described_class.forgejo_release("user", repo, "v1.0", cask:)).to eq("v1.0 is a Forgejo pre-release.")
    end
  end

  describe "::forgejo" do
    let(:repository) do
      { "fork" => false, "forks_count" => 0, "watchers_count" => 0, "stars_count" => 75,
        "created_at" => "2026-06-26T00:00:00Z" }
    end

    before { allow(Date).to receive(:today).and_return(Date.new(2026, 7, 26)) }

    def forgejo_problem(repository, self_submission: false)
      mock_curl_output stdout: repository.to_json
      described_class.forgejo("user", repo, self_submission:)
    end

    it "accepts notable repositories that are at least 30 days old" do
      expect(forgejo_problem(repository)).to be_nil
    end

    it "returns nil for a repository that cannot be fetched" do
      mock_curl_output success: false

      expect(described_class.forgejo("user", repo)).to be_nil
    end

    it "reports forks" do
      expect(forgejo_problem(repository.merge("fork" => true))).to eq("Forgejo fork (not canonical repository)")
    end

    it "reports repositories below every notability threshold" do
      expect(forgejo_problem(repository.merge("stars_count" => 74)))
        .to eq("Forgejo repository not notable enough (<30 forks, <30 watchers and <75 stars)")
    end

    it "triples the notability thresholds for self-submissions" do
      expect(forgejo_problem(repository, self_submission: true))
        .to eq("Self-submitted Forgejo repository not notable enough (<90 forks, <90 watchers and <225 stars)")
    end

    it "reports notable repositories that are less than 30 days old" do
      expect(forgejo_problem(repository.merge("created_at" => "2026-06-27T00:00:00Z")))
        .to eq("Forgejo repository too new (29 days old, 30 days required)")
    end
  end

  describe "::forgejo_tag_from_url" do
    it "finds tags in basic urls" do
      url = "https://codeberg.org/Aviac/codeberg-cli/archive/v0.4.11.tar.gz"
      expect(described_class.forgejo_tag_from_url(url)).to eq("v0.4.11")
    end

    it "finds tags in urls with subgroups" do
      url = "https://codeberg.org/Aviac/codeberg-cli/archive/some/test/1.2.3.tar.gz"
      expect(described_class.forgejo_tag_from_url(url)).to eq("some/test/1.2.3")
    end

    it "finds tags in orgs/repos with special characters" do
      url = "https://codeberg.org/Aviaca-b_cv/codeberg-cli/archive/v0.4.11.tar.gz"
      expect(described_class.forgejo_tag_from_url(url)).to eq("v0.4.11")
    end
  end
end
