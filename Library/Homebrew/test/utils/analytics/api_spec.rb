# typed: strict
# frozen_string_literal: true

require "utils/analytics/api"

RSpec.describe Utils::Analytics::API do
  sig { returns(Utils::Analytics::API) }
  subject(:command) { described_class.new }

  sig { returns(Pathname) }
  let(:cache) { HOMEBREW_CACHE/"analytics/github/Homebrew/brew/2026-01-01-2026-10-23.json" }

  before do
    allow_any_instance_of(described_class).to receive(:sleep)
  end

  it "generates Homebrew environment configuration analytics" do
    expect(Utils::Analytics::API::CATEGORIES).to include("homebrew-env-config")
  end

  context "with InfluxDB data for two categories" do
    before do
      stub_const("Utils::Analytics::API::CATEGORIES", %w[core-install os-version])
      stub_const("Utils::Analytics::API::DAYS", ["30"])
      influx = instance_double(Utils::Analytics::Influx, setup_python: nil, venv_python: Pathname("python"),
                               influxdb_query_script: Pathname("query.py"), query: [{ total_count: 42 }])
      allow(Utils::Analytics::Influx).to receive(:new).and_return(influx)
      allow(SystemCommand).to receive(:safe_system).with(Pathname("python"), Pathname("query.py"), "--check")

      allow(command).to receive_messages(generate_repositories: nil, generate_releases: nil,
                                         generate_formula_history: nil, generate_github_packages: nil)
    end

    sig { returns(T::Array[String]) }
    let(:files) do
      mktmpdir.cd do
        Utils::Analytics.write_api("security", "corpus", { count: 1 })
        Utils::Analytics.write_api("security", "current", { count: 2 })
        Utils::Analytics.write_api("github", "history", { count: 3 })
        Utils::Analytics.write_api("install", "obsolete", { count: 4 })
        command.generate

        Dir.glob("{_data,api}/analytics/**/*.json")
      end
    end

    it "replaces InfluxDB reports without deleting security or Git reports" do
      expect(files).to match_array(%w[
        _data/analytics/install/homebrew-core/30d.json
        _data/analytics/os-version/30d.json
        api/analytics/install/homebrew-core/30d.json
        api/analytics/os-version/30d.json
        _data/analytics/security/corpus.json
        _data/analytics/security/current.json
        api/analytics/security/corpus.json
        api/analytics/security/current.json
        _data/analytics/github/history.json
        api/analytics/github/history.json
      ])
    end

    it "retries a query that exits", :aggregate_failures do
      allow(Utils::Analytics::Influx.new).to receive(:query)
        .and_invoke(->(**) { raise SystemExit }, ->(**) { [{ total_count: 42 }] })

      expect { files }.to output(%r{^Retrying core-install \(1/3\)\.\.\.$}).to_stdout
      expect(files).to include("_data/analytics/install/homebrew-core/30d.json")
    end

    it "gives up on a query that keeps exiting" do
      allow(Utils::Analytics::Influx.new).to receive(:query).and_raise(SystemExit)

      expect { files }.to raise_error(SystemExit).and output(%r{^Retrying core-install \(3/3\)\.\.\.$}).to_stdout
    end
  end

  context "with matching core install analytics" do
    before do
      ENV.delete("HOMEBREW_NO_INSTALL_FROM_API")
      allow(CoreTap.instance).to receive_messages(installed?: true, formula_dir: mktmpdir)
      (CoreTap.instance.formula_dir/"wget.rb").write("")
      (CoreTap.instance.formula_dir/"missing.rb").write("")
      allow(Homebrew::API::Formula).to receive(:all_formulae).and_return({ "api-only" => {} })
      allow(GitHubPackages).to receive(:downloads).with("missing").and_return(nil)
      allow(GitHubPackages).to receive(:downloads).with("wget").and_return(
        GitHubPackages::Downloads.new(source: "https://github.com/example", all_time: 10_000,
                                      last_30_days: 1500, start_date: "2026-09-24", end_date: "2026-10-23",
                                      fetched_at: "2026-10-23T12:00:00Z"),
      )
    end

    sig { returns(T::Hash[String, Object]) }
    let(:report) do
      mktmpdir.cd do
        Pathname("_data/analytics/install/homebrew-core").mkpath
        Pathname("_data/analytics/install/homebrew-core/30d.json").write(JSON.generate({
          start_date: "2026-09-23", end_date: "2026-10-23",
          formulae: { "wget" => [{ count: "700" }, { count: "50" }] }
        }))
        described_class.new.generate_github_packages

        JSON.parse(Pathname("_data/analytics/github-packages/30d.json").read)
      end
    end

    it "compares package downloads" do
      expect(report).to include({
        "totals"               => { "all_time" => 10_000, "last_30_days" => 1500, "analytics_30d" => 750,
                      "analytics_ratio" => 2.0 },
        "unavailable_formulae" => ["missing"],
        "formulae"             => { "wget" => include("analytics_30d"   => 750,
                                                      "analytics_ratio" => 2.0,
                                                      "all_time"        => 10_000) },
      })
    end

    it "selects formulae from the API when homebrew/core is not tapped" do
      allow(CoreTap.instance).to receive(:installed?).and_return(false)
      allow(GitHubPackages).to receive(:downloads).with("api-only").and_return(nil)

      expect(report).to include("catalog_formulae" => 1, "unavailable_formulae" => ["api-only"])
    end
  end

  context "without the search pagination limit" do
    before do
      allow(GitHub::API).to receive(:open_rest).with(
        /q=repo%3AHomebrew%2Fbrew\+is%3Apr\+created%3A2025-10-23\.\.2026-10-22&per_page=1\z/,
      ).and_return({ "total_count" => 2000, "incomplete_results" => false })
      allow(GitHub::API).to receive(:open_rest).with(
        /q=repo%3AHomebrew%2Fbrew\+is%3Aissue\+created%3A2025-10-23\.\.2026-10-22&per_page=1\z/,
      ).and_return({ "total_count" => 123, "incomplete_results" => false })
    end

    it "counts PRs and issues separately" do
      expect(described_class.new.github_activity("Homebrew/brew", from: "2025-10-23", to: "2026-10-23"))
        .to include("pull_requests_opened" => 2000, "issues_opened" => 123)
    end
  end

  context "with a shared paginated list" do
    before do
      cache.dirname.mkpath
      cache.write(JSON.generate({ "pull_requests_opened" => 100, "issues_opened" => 20,
                                  "github_fetched_at" => "2026-10-23T02:00:00Z" }))
      allow(Time).to receive(:now).and_return(Time.utc(2026, 10, 24, 2))
      allow(GitHub::API).to receive(:open_rest).with(%r{/repos/Homebrew/brew/issues\?})
                                               .and_return([
                                                 { "number" => 104, "created_at" => "2026-10-24T01:00:00Z" },
                                                 { "number" => 103, "created_at" => "2026-10-23T12:00:00Z",
                                                   "pull_request" => {} },
                                                 { "number" => 102, "created_at" => "2026-10-23T10:00:00Z" },
                                                 { "number" => 101, "created_at" => "2026-10-22T12:00:00Z" },
                                               ])
    end

    it "increments completed-day PR and issue counts" do
      expect(described_class.new.github_activity("Homebrew/brew", from: "2026-01-01", to: "2026-10-24"))
        .to include("pull_requests_opened" => 101, "issues_opened" => 21, "github_queries" => 1)
    end
  end

  context "with a cached search baseline and full pages" do
    sig { returns(T::Array[String]) }
    let(:pages) { [] }

    before do
      cache.dirname.mkpath
      cache.write(JSON.generate({ "pull_requests_opened" => 100, "issues_opened" => 20,
                                  "github_fetched_at" => "2026-10-23T02:00:00Z" }))
      allow(Time).to receive(:now).and_return(Time.utc(2026, 10, 24, 2))
      allow(GitHub::API).to receive(:open_rest) do |url|
        pages << url
        if url.include?("/search/issues?")
          { "total_count" => 200, "incomplete_results" => false }
        else
          Array.new(100) { |i| { "number" => i, "created_at" => "2026-10-23T12:00:00Z" } }
        end
      end
    end

    it "falls back within twice the search-only budget" do
      counts = described_class.new.github_activity("Homebrew/brew", from: "2026-01-01", to: "2026-10-24")
      expect([pages.size, counts]).to match([4, include("pull_requests_opened" => 200, "issues_opened" => 200,
                                                        "github_queries" => 4, "github_method" => "search baseline")])
    end
  end

  context "when new records shift the pagination boundary" do
    before do
      cache.dirname.mkpath
      cache.write(JSON.generate({ "pull_requests_opened" => 100, "issues_opened" => 20,
                                  "github_fetched_at" => "2026-10-23T02:00:00Z" }))
      page = Array.new(100) { |i| { "number" => i, "created_at" => "2026-10-23T12:00:00Z" } }
      allow(GitHub::API).to receive(:open_rest).with(%r{/repos/Homebrew/brew/issues\?})
                                               .and_return(page, [page.last])
    end

    it "counts a record only once" do
      expect(described_class.new.github_activity("Homebrew/brew", from: "2026-01-01", to: "2026-10-24"))
        .to include("pull_requests_opened" => 100, "issues_opened" => 120, "github_queries" => 2)
    end
  end

  context "with tracked brew.sh posts" do
    sig { returns(Utils::Analytics::API) }
    let!(:test_command) { described_class.new(homebrew_site: "/example/brew.sh") }

    before do
      allow(Utils).to receive(:safe_popen_read)
        .with("git", "-C", "/example/brew.sh", "ls-tree", "-r", "--name-only", "HEAD", "--", "_posts")
        .and_return("_posts/2026-09-13-homebrew-7.0.0.md\n_posts/2018-08-05-security-incident-disclosure.md\n" \
                    "_posts/2024-07-30-homebrew-security-audit.md\n")
    end

    it "reads release announcements and disclosures" do
      expect(test_command.blog_posts).to eq([
        { "date" => "2026-09-13", "url" => "https://brew.sh/2026/09/13/homebrew-7.0.0/", "version" => "7.0.0" },
        { "date" => "2018-08-05", "url" => "https://brew.sh/2018/08/05/security-incident-disclosure/" },
      ])
    end

    it "links releases to their announcements" do
      allow(Utils::Analytics::Releases).to receive(:new).and_return(
        instance_double(Utils::Analytics::Releases,
                        report: { "releases" => [{ "version" => "7.0.0" }, { "version" => "6.9.0" }] }),
      )

      mktmpdir.cd do
        test_command.generate_releases

        expect(JSON.parse(Pathname("_data/analytics/releases/history.json").read).fetch("releases"))
          .to eq([{ "version" => "7.0.0", "blog_url" => "https://brew.sh/2026/09/13/homebrew-7.0.0/" },
                  { "version" => "6.9.0" }])
      end
    end

    context "with repository activity in two years" do
      before do
        periods = [{ "period" => "2018" }, { "period" => "2017" }]
        allow(Utils::Analytics::Repository).to receive(:new).and_return(
          instance_double(Utils::Analytics::Repository, rows: periods, author_identities: {}),
        )
        allow(test_command).to receive_messages(github_activity: {}, repository_advisories: [])
      end

      it "counts disclosures in the year they were published for Homebrew/brew only" do
        mktmpdir.cd do
          test_command.generate_repositories(repositories: { "Homebrew/brew"          => Pathname.pwd,
                                                             "Homebrew/homebrew-core" => Pathname.pwd })
          history = JSON.parse(Pathname("_data/analytics/github/history.json").read).fetch("repositories")

          expect(history.transform_values { |repo| repo.fetch("rows").map { |row| row["security_disclosures"] } })
            .to eq("Homebrew/brew" => [1, 0], "Homebrew/homebrew-core" => [0, 0])
        end
      end
    end
  end

  it "rejects incomplete GitHub counts" do
    allow(GitHub::API).to receive(:open_rest).and_return({ "total_count" => 100, "incomplete_results" => true })

    expect { described_class.new.github_activity("Homebrew/brew", from: "2025-10-23", to: "2026-10-23") }
      .to raise_error(RuntimeError, /Incomplete GitHub search/)
  end

  it "reports no activity for an empty date range without querying GitHub", :aggregate_failures do
    expect(GitHub::API).not_to receive(:open_rest)

    expect(command.github_activity("Homebrew/brew", from: "2026-10-23", to: "2026-10-23"))
      .to include("pull_requests_opened" => 0, "issues_opened" => 0, "github_queries" => 0)
  end

  context "when daily counts are cached" do
    before do
      cache = HOMEBREW_CACHE/"analytics/github/Homebrew/brew/2026-01-01-2026-12-31.json"
      cache.dirname.mkpath
      cache.write(JSON.generate({ "pull_requests_opened" => 100, "issues_opened" => 20,
                                  "github_fetched_at" => "2026-12-31T02:00:00Z" }))
      allow(Time).to receive(:now).and_return(Time.utc(2027, 1, 1, 2))
      allow(GitHub::API).to receive(:open_rest).with(%r{/search/issues\?})
                                               .and_return({ "total_count" => 123, "incomplete_results" => false })
    end

    it "reconciles ended years with searches even" do
      expect(described_class.new.github_activity("Homebrew/brew", from: "2026-01-01", to: "2027-01-01"))
        .to include("pull_requests_opened" => 123, "issues_opened" => 123, "github_queries" => 2)
    end
  end

  context "when a later day is queried" do
    before do
      allow(GitHub::API).to receive(:open_rest).and_return({ "total_count" => 123, "incomplete_results" => false })
      allow(Time).to receive(:now).and_return(Time.utc(2026, 10, 23))
      command.github_activity("Homebrew/brew", from: "2025-01-01", to: "2026-01-01")
      allow(Time).to receive(:now).and_return(Time.utc(2026, 10, 24))
    end

    it "keeps completed years cached" do
      expect(GitHub::API).not_to receive(:open_rest)

      command.github_activity("Homebrew/brew", from: "2025-01-01", to: "2026-01-01")
    end
  end

  it "ranks the download subset using total install events, with deterministic ties" do
    expect(described_class.new.download_formula_names({ "z" => 10, "b" => 100, "a" => 100 }, limit: 2))
      .to eq(%w[a b])
  end

  context "with a partial snapshot on the last day of the year" do
    before do
      allow(Time).to receive(:now).and_return(Time.utc(2026, 12, 31, 12))
      allow(GitHub::API).to receive(:open_rest).and_return({ "total_count" => 123, "incomplete_results" => false })
      command.github_activity("Homebrew/brew", from: "2026-01-01", to: "2027-01-01")
      allow(Time).to receive(:now).and_return(Time.utc(2027, 1, 1, 2))
      allow(GitHub::API).to receive(:open_rest).and_return({ "total_count" => 150, "incomplete_results" => false })
    end

    it "refreshes the snapshot before freezing the annual count" do
      expect(command.github_activity("Homebrew/brew", from: "2026-01-01", to: "2027-01-01"))
        .to include("pull_requests_opened" => 150, "issues_opened" => 150)
    end
  end

  context "with paginated advisories" do
    before do
      url = "https://api.github.com/repos/Homebrew/brew/security-advisories?state=published&per_page=100"
      next_url = "https://api.github.com/repositories/53238813/security-advisories?state=published&after=cursor"
      allow(GitHub::API).to receive(:open_rest).with(url, return_headers: true)
                                               .and_return([[{ "published_at" => "2025-01-01" }],
                                                            "Link: <#{next_url}>; rel=\"next\""])
      allow(GitHub::API).to receive(:open_rest).with(next_url, return_headers: true)
                                               .and_return([[{ "published_at" => "2026-01-01" }], ""])
    end

    it "follows the advisory cursor" do
      expect(described_class.new.repository_advisories("Homebrew/brew")).to eq(%w[2025-01-01 2026-01-01])
    end
  end

  it "rejects an advisory cursor that points at another endpoint" do
    allow(GitHub::API).to receive(:open_rest)
      .and_return([[], 'Link: <https://api.github.com/repos/Homebrew/brew/issues?page=2>; rel="next"'])

    expect { command.repository_advisories("Homebrew/brew") }
      .to raise_error(RuntimeError, "Invalid advisory pagination URL")
  end

  context "when the GitHub API is disabled and the advisory cache is stale" do
    sig { returns(Pathname) }
    let(:test_cache) { HOMEBREW_CACHE/"analytics/github/Homebrew/brew/advisories.json" }

    before do
      test_cache.dirname.mkpath
      test_cache.write(JSON.generate({ fetched_at: "2025-01-01T00:00:00Z", dates: ["2024-12-31"] }))
      ENV["HOMEBREW_NO_GITHUB_API"] = "1"
    end

    it "rejects advisory refreshes without changing the cache", :aggregate_failures do
      expect { described_class.new.repository_advisories("Homebrew/brew") }
        .to raise_error(RuntimeError, /require the GitHub API/)
      expect(JSON.parse(test_cache.read)).to eq("fetched_at" => "2025-01-01T00:00:00Z", "dates" => ["2024-12-31"])
    end
  end

  it "can read today's advisory cache when the GitHub API is disabled" do
    cache = HOMEBREW_CACHE/"analytics/github/Homebrew/brew/advisories.json"
    cache.dirname.mkpath
    cache.write(JSON.generate({ fetched_at: Time.now.utc.iso8601, dates: ["2024-12-31"] }))
    ENV["HOMEBREW_NO_GITHUB_API"] = "1"

    expect(described_class.new.repository_advisories("Homebrew/brew")).to eq(["2024-12-31"])
  end

  context "when the GitHub API is disabled and the activity cache is stale" do
    before do
      cache.dirname.mkpath
      cache.write(JSON.generate({ "pull_requests_opened" => 100, "issues_opened" => 20,
                                  "github_fetched_at" => "2026-10-23T02:00:00Z" }))
      ENV["HOMEBREW_NO_GITHUB_API"] = "1"
    end

    it "does not advance activity caches", :aggregate_failures do
      expect { described_class.new.github_activity("Homebrew/brew", from: "2026-01-01", to: "2026-10-24") }
        .to raise_error(RuntimeError, /require the GitHub API/)
      expect(cache.dirname.children).to eq([cache])
    end
  end

  context "with exclusive end dates" do
    before do
      allow(Time).to receive(:now).and_return(Time.utc(2026, 10, 23))
      allow(Utils::Analytics::Repository).to receive(:new).and_return(
        instance_double(Utils::Analytics::Repository,
                        rows: [{ "period" => "current", "pull_requests_merged" => 7 },
                               { "period" => "2025", "pull_requests_merged" => 3 }], author_identities: {}),
      )
      allow(command).to receive_messages(github_activity:       { "pull_requests_merged" => 0 },
                                         repository_advisories: %w[2024-12-31
                                                                   2025-01-01 2025-12-31 2026-01-01])
    end

    sig { returns(T::Array[T::Hash[String, Object]]) }
    let(:rows) do
      mktmpdir.cd do
        command.generate_repositories(repositories: { "Homebrew/brew" => Pathname.pwd })

        JSON.parse(Pathname("_data/analytics/github/history.json").read).dig("repositories", "Homebrew/brew",
                                                                             "rows")
      end
    end

    it "publishes current totals and annual advisory counts" do
      expect(rows).to eq([
        { "period" => "current", "pull_requests_opened" => 0, "issues_opened" => 0,
          "security_advisories" => 2, "security_disclosures" => 0, "pull_requests_merged" => 3,
          "start_date" => "2009-01-01", "end_date" => "2026-10-23" },
        { "period" => "2025", "security_advisories" => 2, "security_disclosures" => 0, "pull_requests_merged" => 3,
          "start_date" => "2025-01-01", "end_date" => "2026-01-01" },
      ])
    end
  end

  context "with a partial formula backfill" do
    before do
      allow(Utils::Analytics::Repository).to receive(:new)
        .and_return(instance_double(Utils::Analytics::Repository, rows: [{ "period" => "current", "formulae" => 7 }]))
    end

    sig { returns(T::Array[T.nilable(Integer)]) }
    let(:totals) do
      mktmpdir.cd do
        [true, false].map do |complete|
          allow(Utils::Analytics::FormulaHistory).to receive(:new).and_return(
            instance_double(Utils::Analytics::FormulaHistory,
                            report: { "complete" => complete, "rows" => [{ "period" => "current" }] }),
          )
          command.generate_formula_history
          JSON.parse(Pathname("_data/analytics/formula-history/history.json").read).dig("rows", 0, "formulae")
        end
      end
    end

    it "adds catalogue totals only when the formula backfill is complete" do
      expect(totals).to eq([7, nil])
    end
  end

  context "with a legacy repository" do
    sig { returns(Utils::Analytics::API) }
    let!(:test_command) { described_class.new(legacy_homebrew: mktmpdir.to_s) }

    before do
      allow(Utils::Analytics::Repository).to receive(:new).and_return(
        instance_double(Utils::Analytics::Repository, rows: [{ "period" => "current", "contributors" => 42 },
                                                             { "period" => "2015", "contributors" => 2 }]),
      )
      allow(test_command).to receive_messages(github_activity:       { "pull_requests_opened" => 123 },
                                              repository_advisories: [])
    end

    it "includes it as a separate source" do
      mktmpdir.cd do
        test_command.generate_repositories(repositories: {})

        expect(JSON.parse(Pathname("_data/analytics/github/history.json").read).fetch("repositories"))
          .to match("Homebrew/legacy-homebrew" => {
            "source" => "https://github.com/Homebrew/legacy-homebrew",
            "rows"   => [include("contributors" => 42, "pull_requests_opened" => 123),
                         include("period" => "2015", "pull_requests_opened" => 123)],
          })
      end
    end
  end

  context "with current and historical repository activity" do
    before do
      allow(Time).to receive(:now).and_return(Time.utc(2026, 10, 24))
      allow(Utils::Analytics::Repository).to receive(:new).and_return(
        instance_double(Utils::Analytics::Repository,
                        rows:              [{ "period" => "current", "pull_requests_merged" => 999 },
                                            { "period" => "2026", "pull_requests_merged" => 9 },
                                            { "period" => "2025", "pull_requests_merged" => 990 }],
                        author_identities: {}),
      )
    end

    sig { returns(T::Array[T::Hash[String, Object]]) }
    let(:rows) do
      mktmpdir.cd do
        Pathname("history.json").write(JSON.generate({
          github: { through_year: 2025, repositories: { "Homebrew/brew" => {
            rows: [{ period: "current", pull_requests_opened: 999 },
                   { period: "2026", pull_requests_opened: 999 },
                   { period: "2025", pull_requests_opened: 100, pull_requests_merged: 80,
                     issues_opened: 20, security_advisories: 2 }],
          } } },
        }))
        command = described_class.new(history: "history.json")
        allow(command).to receive(:repository_advisories).and_return([])
        allow(command).to receive(:github_activity).and_raise("Unexpected historical or all-time search")
        allow(command).to receive(:github_activity).with("Homebrew/brew", from: "2026-01-01", to: "2026-10-24")
                                                   .and_return({ "pull_requests_opened" => 10, "issues_opened" => 3 })
        command.generate_repositories(repositories: { "Homebrew/brew" => Pathname.pwd })

        JSON.parse(Pathname("_data/analytics/github/history.json").read)
            .dig("repositories", "Homebrew/brew", "rows")
      end
    end

    it "uses frozen years and sums current counts without all-time searches" do
      expect(rows).to match([include("period" => "current", "pull_requests_opened" => 110,
                                     "pull_requests_merged" => 89,
                                     "issues_opened" => 23, "security_advisories" => 2),
                             include("period" => "2026", "pull_requests_opened" => 10, "pull_requests_merged" => 9),
                             include("period" => "2025", "pull_requests_opened" => 100,
                                     "pull_requests_merged" => 80)])
    end
  end

  it "rejects an archive that freezes the current year" do
    mktmpdir.cd do
      Pathname("history.json").write(JSON.generate({ github: { through_year: Time.now.utc.year } }))

      expect { described_class.new(history: "history.json").archived_report("github") }
        .to raise_error(UsageError, /exclude the current and future years/)
    end
  end

  context "with corrected frozen formula history" do
    before do
      allow(Time).to receive(:now).and_return(Time.utc(2026, 10, 24))
      allow(Utils::Analytics::FormulaHistory).to receive(:new).and_return(
        instance_double(Utils::Analytics::FormulaHistory, report: {
          "complete" => true, "rows" => [{ "period" => "current", "versions" => 999 },
                                         { "period" => "2026", "versions" => 20 },
                                         { "period" => "2025", "versions" => 979 }]
        }),
      )
      allow(Utils::Analytics::Repository)
        .to receive(:new).and_return(instance_double(Utils::Analytics::Repository, rows: []))
    end

    sig { returns(T::Hash[String, Object]) }
    let(:report) do
      mktmpdir.cd do
        Pathname("history.json").write(JSON.generate({ "formula-history" => {
          through_year: 2025, start_year: 2021,
          rows: [{ period: "current", versions: 999 }, { period: "2026", versions: 999 },
                 { period: "2025", versions: 10 }],
          historical_backfill: { method: "Reconstructed formula metadata" }
        } }))
        described_class.new(history: "history.json").generate_formula_history

        JSON.parse(Pathname("_data/analytics/formula-history/history.json").read)
      end
    end

    it "sums corrected frozen formula counts into the current row" do
      expect(report).to include({ "rows"                => [include("period" => "current", "versions" => 30),
                                                            include("period" => "2026", "versions" => 20),
                                                            include("period" => "2025", "versions" => 10)],
                                  "historical_backfill" => { "method" => "Reconstructed formula metadata" } })
    end
  end

  context "with archived release rows" do
    before do
      allow(Time).to receive(:now).and_return(Time.utc(2026, 10, 24))
      allow(Utils::Analytics::Releases).to receive(:new).and_return(
        instance_double(Utils::Analytics::Releases, report: {
          "years"      => [{ "period" => "current", "releases" => 2 }, { "period" => "2026", "releases" => 1 },
                           { "period" => "2025", "releases" => 1 }],
          "releases"   => [{ "version" => "6.0.0", "date" => "2026-01-01", "commits" => 20 },
                           { "version" => "5.0.0", "date" => "2025-01-01", "commits" => 10 }],
          "aggregates" => [{ "version" => "6.0.0", "date" => "2026-01-01", "commits" => 30 },
                           { "version" => "5.0.0", "date" => "2025-01-01", "commits" => 15 }],
        }),
      )
    end

    sig { returns(T::Hash[String, Object]) }
    let(:report) do
      mktmpdir.cd do
        Pathname("history.json").write(JSON.generate({ releases: {
          through_year: 2025,
          years:        [{ period: "current", releases: 999 }, { period: "2026", releases: 999 },
                         { period: "2025", releases: 1 }],
          releases:     [{ version: "6.0.0", date: "2026-01-01", commits: 999 },
                         { version: "5.0.0", date: "2025-01-01", commits: 11 }],
          aggregates:   [{ version: "6.0.0", date: "2026-01-01", commits: 999 },
                         { version: "5.0.0", date: "2025-01-01", commits: 16 }],
        } }))
        described_class.new(history: "history.json").generate_releases

        JSON.parse(Pathname("_data/analytics/releases/history.json").read)
      end
    end

    it "uses archived release rows only through the completed-year cutoff" do
      expect(report).to eq({ "years"      => [{ "period" => "current", "releases" => 2 },
                                              { "period" => "2026", "releases" => 1 },
                                              { "period" => "2025", "releases" => 1 }],
                             "releases"   => [{ "version" => "6.0.0", "date" => "2026-01-01", "commits" => 20 },
                                              { "version" => "5.0.0", "date" => "2025-01-01", "commits" => 11 }],
                             "aggregates" => [{ "version" => "6.0.0", "date" => "2026-01-01", "commits" => 30 },
                                              { "version" => "5.0.0", "date" => "2025-01-01", "commits" => 16 }] })
    end
  end

  context "when reconstructing a lost checkpoint" do
    sig { returns(Utils::Analytics::FormulaHistory) }
    let(:history) { instance_double(Utils::Analytics::FormulaHistory) }

    before do
      allow(Utils::Analytics::FormulaHistory).to receive(:new).and_return(history)
      allow(Utils::Analytics::Repository)
        .to receive(:new).and_return(instance_double(Utils::Analytics::Repository, rows: []))
    end

    it "keeps the archived formula baseline" do
      mktmpdir.cd do
        Pathname("history.json").write(JSON.generate({ "formula-history" => {
          through_year: Time.now.utc.year - 1, start_year: 2021, rows: []
        } }))
        expect(history).to receive(:report).with(start_year: 2021).and_return({ "complete" => false, "rows" => [] })

        described_class.new(history: "history.json").generate_formula_history
      end
    end

    it "rejects a formula history report without rows" do
      allow(history).to receive(:report).and_return({ "complete" => true, "rows" => nil })

      expect { command.generate_formula_history }.to raise_error(RuntimeError, "Invalid formula history rows")
    end
  end

  it "does not treat a row that is not a hash as historical" do
    expect(command.historical_row?("2024", { "through_year" => 2025 })).to be(false)
  end

  context "with an archived legacy repository" do
    before do
      allow(GitHub::API).to receive(:open_rest).and_raise("Unexpected GitHub query")
      allow(Utils::Analytics::Repository).to receive(:new).and_return(
        instance_double(Utils::Analytics::Repository, rows: [{ "period" => "2015" }, { "period" => "2014" }]),
      )
    end

    it "does not query GitHub for years missing from the archive" do
      mktmpdir.cd do
        Pathname("history.json").write(JSON.generate({ github: { through_year: 2015, repositories: {
          "Homebrew/legacy-homebrew" => { rows: [{ period: "2014", pull_requests_opened: 5 }] },
        } } }))
        described_class.new(history: "history.json", legacy_homebrew: Dir.pwd).generate_repositories(repositories: {})

        expect(JSON.parse(Pathname("_data/analytics/github/history.json").read)
                   .dig("repositories", "Homebrew/legacy-homebrew", "rows"))
          .to match([include("period" => "2015", "pull_requests_opened" => 0, "issues_opened" => 0),
                     { "period" => "2014", "pull_requests_opened" => 5 }])
      end
    end
  end

  context "with overlapping repository contributors" do
    sig { returns(T::Hash[String, Pathname]) }
    subject(:repositories) do
      {
        "Homebrew/brew"            => { "2025" => %w[a b], "2026" => %w[a] },
        "Homebrew/homebrew-core"   => { "2025" => %w[b c], "2026" => %w[c] },
        "Homebrew/homebrew-cask"   => { "2025" => %w[a c], "2026" => %w[d] },
        "Homebrew/legacy-homebrew" => { "2025" => %w[legacy-only] },
      }.to_h do |name, authors|
        allow(Utils::Analytics::Repository).to receive(:new).with(Pathname(name), name).and_return(
          instance_double(Utils::Analytics::Repository, rows: [], author_identities: authors),
        )
        [name, Pathname(name)]
      end
    end

    before do
      allow(Time).to receive(:now).and_return(Time.utc(2026, 10, 23))
      allow(command).to receive(:repository_advisories).and_return([])
    end

    sig { returns(T::Array[T::Hash[String, Object]]) }
    let(:rows) do
      mktmpdir.cd do
        command.generate_repositories(repositories:)

        JSON.parse(Pathname("_data/analytics/github/history.json").read).dig("combined_contributors", "rows")
      end
    end

    it "deduplicates contributors across the three primary repositories and years" do
      expected = [{ "period" => "current", "contributors" => 4, "new_contributors" => 4 },
                  { "period" => "2025", "contributors" => 3, "new_contributors" => 3 },
                  { "period" => "2026", "contributors" => 3, "new_contributors" => 1 }]
      expect(rows).to include(*expected)
    end
  end

  context "with archived combined contributors" do
    before do
      allow(Time).to receive(:now).and_return(Time.utc(2026, 10, 23))
      allow(Utils::Analytics::Repository).to receive(:new).and_return(
        instance_double(Utils::Analytics::Repository,
                        rows: [], author_identities: { "2024" => ["a"], "2025" => ["b"], "2026" => ["c"] }),
      )
    end

    sig { returns(T::Array[T::Hash[String, Object]]) }
    let(:rows) do
      mktmpdir.cd do
        Pathname("history.json").write(JSON.generate({
          github: { through_year: 2024, combined_contributors: {
            rows: %w[current 2026 2025 2024].map do |period|
              { period:, contributors: 99, new_contributors: 99 }
            end,
          } },
        }))
        command = described_class.new(history: "history.json")
        allow(command).to receive(:repository_advisories).and_return([])
        command.generate_repositories(repositories: { "Homebrew/brew" => Pathname.pwd })

        JSON.parse(Pathname("_data/analytics/github/history.json").read)
            .dig("combined_contributors", "rows")
            .first(4)
      end
    end

    it "uses archived combined contributors only through the completed-year cutoff" do
      expect(rows).to eq([{ "period" => "current", "contributors" => 3, "new_contributors" => 3 },
                          { "period" => "2026", "contributors" => 1, "new_contributors" => 1 },
                          { "period" => "2025", "contributors" => 1, "new_contributors" => 1 },
                          { "period" => "2024", "contributors" => 99, "new_contributors" => 99 }])
    end
  end
end
