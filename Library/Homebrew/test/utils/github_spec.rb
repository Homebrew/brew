# typed: true
# frozen_string_literal: true

require "utils/github"

RSpec.describe GitHub do
  describe "::sponsorship_tiers" do
    it "returns published tiers with one-time prices spread over twelve months" do
      allow(GitHub::API).to receive(:open_graphql).with(
        a_string_including("tiers(first: 100, includeUnpublished: false)", "description",
                           "monthlyPriceInDollars", "isOneTime"),
        variables: { user: "Homebrew" }, scopes: ["user"],
      ).and_return("organization" => {
        "sponsorsListing" => {
          "tiers" => {
            "nodes" => [
              { "description" => "Logo in our README", "monthlyPriceInDollars" => 1500, "isOneTime" => false },
              { "description" => "Logo for twelve months", "monthlyPriceInDollars" => 12_000, "isOneTime" => true },
              nil,
            ],
          },
        },
      })

      expect(described_class.sponsorship_tiers("Homebrew"))
        .to eq([{ description: "Logo in our README", monthly_amount: 1500 },
                { description: "Logo for twelve months", monthly_amount: 1000 }])
    end
  end

  describe "::sponsorships" do
    test_each([nil, 0, 1750].product(%w[User Organization], [false, true])) do |monthly_amount, type, one_time|
      it "handles $#{monthly_amount.inspect} #{type} sponsorships with one-time payments #{one_time}" do
        allow(GitHub::API).to receive(:paginate_graphql).with(
          a_string_including("monthlyPriceInDollars", "description", "__typename",
                             "isOneTimePayment", "tierSelectedAt"),
          variables: { user: "Homebrew" }, scopes: ["user"], raise_errors: false,
        ).and_yield("data" => {
          "organization" => {
            "sponsorshipsAsMaintainer" => {
              "nodes"    => [{
                "isOneTimePayment" => one_time,
                "tierSelectedAt"   => "2026-10-01T00:00:00Z",
                "sponsorEntity"    => { "__typename" => type, "login" => "sponsor", "name" => nil },
                "tier"             => monthly_amount && {
                  "monthlyPriceInDollars" => monthly_amount,
                  "description"           => "Name and logo in our README",
                },
              }],
              "pageInfo" => { "hasNextPage" => false },
            },
          },
        })

        sponsor = {
          type:,
          login:            "sponsor",
          name:             "sponsor",
          monthly_amount:   monthly_amount || 0,
          tier_description: (monthly_amount && "Name and logo in our README").to_s,
          started_at:       "2026-10-01T00:00:00Z",
        }
        expect(described_class.sponsorships("Homebrew")).to eq(one_time ? [] : [sponsor])
      end
    end
  end

  describe "::members_by_team" do
    it "uses the login of a member without a name" do
      allow(GitHub::API).to receive(:open_graphql).and_return({
        "organization" => {
          "teams" => { "nodes" => [{ "name" => "maintainers" }] },
          "team"  => { "members" => { "nodes" => [{ "login" => "alice", "name" => nil }] } },
        },
      })

      expect(described_class.members_by_team("Homebrew", "maintainers")).to eq("alice" => "alice")
    end

    it "reports an inaccessible team without assuming the token scope is missing" do
      allow(GitHub::API).to receive(:open_graphql).and_return({
        "organization" => {
          "teams" => { "nodes" => [] },
          "team"  => nil,
        },
      })

      expect { described_class.members_by_team("Homebrew", "maintainers") }
        .to raise_error(
          GitHub::API::Error,
          "Could not access the team Homebrew/maintainers. Please check that your GitHub account has access to the " \
          "team and that your token has the required permissions.",
        )
    end
  end

  describe "::fork_exists?" do
    it "returns false when the fork is not found" do
      allow(GitHub::API).to receive(:open_rest)
        .with(described_class.url_to("repos", "my-org", "brew"))
        .and_raise(GitHub::API::HTTPNotFoundError, "Not Found")

      expect(described_class.fork_exists?("Homebrew/brew", org: "my-org")).to be(false)
    end
  end

  describe "::fetch_open_pull_requests" do
    def open_pull_requests(title, has_next_page: false)
      {
        "repository" => {
          "pullRequests" => {
            "nodes"    => [{ "number" => 1, "title" => title, "url" => "https://github.com/Homebrew/brew/pull/1" }],
            "pageInfo" => { "hasNextPage" => has_next_page },
          },
        },
      }
    end

    it "returns the URL of a cached pull request on every lookup" do
      allow(GitHub::API).to receive(:open_graphql).and_return(open_pull_requests("foo 1.0"))

      pull_requests = Array.new(2) { described_class.fetch_open_pull_requests("foo", "Homebrew/cached-lookups") }

      expect(pull_requests.flatten.map { |pull_request| pull_request["html_url"] })
        .to eq(["https://github.com/Homebrew/brew/pull/1"] * 2)
    end

    context "when the rate limit is exceeded after the first page" do
      before do
        allow(GitHub::API).to receive(:credentials).and_return(nil)
        rate_limit_exceeded = GitHub::API::RateLimitExceededError.new("API rate limit exceeded", reset:    0,
                                                                                                 resource: "graphql",
                                                                                                 limit:    5000)
        first_page = open_pull_requests("foo 1.0", has_next_page: true)
        allow(GitHub::API).to receive(:open_graphql)
          .and_invoke(->(*, **) { first_page }, ->(*, **) { raise rate_limit_exceeded })
        allow($stderr).to receive(:puts)
      end

      it "returns the matching pull requests from the first page" do
        expect(described_class.fetch_open_pull_requests("foo", "Homebrew/rate-limited-match"))
          .to eq([{ "number" => 1, "title" => "foo 1.0", "html_url" => "https://github.com/Homebrew/brew/pull/1" }])
      end

      it "does not return unrelated pull requests" do
        expect(described_class.fetch_open_pull_requests("bar", "Homebrew/rate-limited-mismatch")).to eq([])
      end
    end
  end

  describe "::fetch_pull_requests" do
    it "returns the usual keys for pull requests found before the rate limit is exceeded while paginating" do
      allow(GitHub::API).to receive_messages(credentials: nil, credentials_type: :env_token)
      rate_limit_exceeded = GitHub::API::RateLimitExceededError.new("API rate limit exceeded", reset:    0,
                                                                                               resource: "graphql",
                                                                                               limit:    5000)
      url = "https://github.com/Homebrew/brew/pull/1"
      first_page = {
        "search" => {
          "nodes"    => [{ "number" => 1, "title" => "foo 1.0", "url" => url, "state" => "OPEN" }],
          "pageInfo" => { "hasNextPage" => true },
        },
      }
      allow(GitHub::API).to receive(:open_graphql)
        .and_invoke(->(*, **) { first_page }, ->(*, **) { raise rate_limit_exceeded })
      allow($stderr).to receive(:puts)

      expect(described_class.fetch_pull_requests("foo", "Homebrew/brew"))
        .to eq([{ "number" => 1, "title" => "foo 1.0", "html_url" => url, "state" => "open" }])
    end
  end

  describe "::API.commit" do
    it "fetches the main branch commit by default", :aggregate_failures do
      commit = { "sha" => "abc123" }

      expect(GitHub::API).to receive(:open_rest).with(
        "https://api.github.com/repos/Homebrew/brew/commits/main",
        request_method: :GET,
      ).and_return(commit)

      expect(GitHub::API.commit("Homebrew", "brew")).to eq(commit)
    end

    it "fetches a commit for a branch ref with path separators", :aggregate_failures do
      commit = { "sha" => "def456" }

      expect(GitHub::API).to receive(:open_rest).with(
        "https://api.github.com/repos/Homebrew/brew/commits/feature%2Ffoo",
        request_method: :GET,
      ).and_return(commit)

      expect(GitHub::API.commit("Homebrew", "brew", branch: "feature/foo")).to eq(commit)
    end
  end

  describe "::search_query_string" do
    it "builds a query with the given hash parameters formatted as key:value" do
      query = described_class.search_query_string(user: "Homebrew", repo: "brew")
      expect(query).to eq("q=user%3AHomebrew+repo%3Abrew&per_page=100")
    end

    it "adds a variable number of top-level string parameters to the query when provided" do
      query = described_class.search_query_string("value1", "value2", user: "Homebrew")
      expect(query).to eq("q=value1+value2+user%3AHomebrew&per_page=100")
    end

    it "turns array values into multiple key:value parameters" do
      query = described_class.search_query_string(user: ["Homebrew", "caskroom"])
      expect(query).to eq("q=user%3AHomebrew+user%3Acaskroom&per_page=100")
    end
  end

  describe "::search_issues" do
    it "queries GitHub issues with the passed parameters", :aggregate_failures do
      issue = { "title" => "Shall we move more things to taps?" }

      expect(GitHub::API).to receive(:open_rest) do |uri|
        expect(uri.to_s).to eq("https://api.github.com/search/issues?" \
                               "q=brew+search+repo%3AHomebrew%2Flegacy-homebrew+" \
                               "author%3AMikeMcQuaid+type%3Aissue+no%3Amilestone&per_page=100")
        { "items" => [issue] }
      end

      expect(described_class.search_issues("brew search",
                                           repo:   "Homebrew/legacy-homebrew",
                                           author: "MikeMcQuaid",
                                           type:   "issue",
                                           no:     "milestone")).to eq([issue])
    end
  end

  describe "::create_issue_comment" do
    it "posts a GitHub issue comment", :aggregate_failures do
      response = { "html_url" => "https://github.com/Homebrew/homebrew-core/issues/123#issuecomment-1" }

      expect(GitHub::API).to receive(:open_rest).with(
        "https://api.github.com/repos/Homebrew/homebrew-core/issues/123/comments",
        data:   { body: "Comment body" },
        scopes: GitHub::CREATE_ISSUE_FORK_OR_PR_SCOPES,
      ).and_return(response)

      expect(described_class.create_issue_comment("Homebrew/homebrew-core", 123, "Comment body")).to eq(response)
    end
  end

  describe "::repository_approved_reviews" do
    test_each(["alice@example.org", nil]) do |email|
      it "uses the reviewer's public profile when the email is #{email.inspect}" do
        allow(GitHub::API).to receive(:open_graphql).with(
          a_string_including("... on User { databaseId }", "... on Organization { databaseId }"),
        ).and_return("repository" => { "pullRequest" => { "reviews" => { "nodes" => [
          { "author" => { "databaseId" => 123 }, "authorAssociation" => "MEMBER" },
        ] } } })
        allow(GitHub::API).to receive(:open_rest).with(
          described_class.url_to("user", 123),
        ).and_return("login" => "alice", "name" => "Alice", "email" => email)

        expect(described_class.repository_approved_reviews("Homebrew", "homebrew-core", 1)).to eq([
          { "login" => "alice", "name" => "Alice", "email" => email || "123+alice@users.noreply.github.com" },
        ])
      end
    end

    it "reads an approved reviewer's public profile", :needs_network do
      reviews = described_class.repository_approved_reviews("Homebrew", "brew", 24789)
      expect(reviews).to include(a_hash_including("email" => a_string_including("@")))
    end

    it "can get reviews for a pull request", :needs_network do
      reviews = described_class.repository_approved_reviews("Homebrew", "homebrew-core", 1, commit: "deadbeef")
      expect(reviews).to eq([])
    end
  end

  describe "::get_workflow_run" do
    it "matches uppercase expected pull request head SHAs" do
      allow(GitHub::API).to receive_messages(open_rest: { "id" => 1 }, open_graphql: {
        "repository" => {
          "pullRequest" => {
            "commits" => {
              "nodes" => [
                {
                  "commit" => {
                    "oid"         => "abcdef",
                    "checkSuites" => { "nodes" => [] },
                  },
                },
              ],
            },
          },
        },
      })

      expect(described_class.get_workflow_run("Homebrew", "homebrew-core", "1", head_sha: "ABCDEF").first).to eq([])
    end

    it "fails when the pull request head has changed" do
      allow(GitHub::API).to receive_messages(open_rest: { "id" => 1 }, open_graphql: {
        "repository" => {
          "pullRequest" => {
            "commits" => {
              "nodes" => [
                {
                  "commit" => {
                    "oid"         => "actual",
                    "checkSuites" => { "nodes" => [] },
                  },
                },
              ],
            },
          },
        },
      })

      expect do
        described_class.get_workflow_run("Homebrew", "homebrew-core", "1", head_sha: "expected")
      end.to raise_error(GitHub::API::Error, /Pull request #1 is at actual but expected expected/)
    end
  end

  describe "::get_artifact_urls" do
    let(:check_suite) do
      [{
        "status"      => "COMPLETED",
        "workflowRun" => {
          "databaseId" => 19_058_874_927,
          "url"        => "https://github.com/Homebrew/homebrew-core/actions/runs/19058874927",
        },
      }]
    end

    before do
      allow(GitHub::API).to receive(:paginate_rest).with(
        "https://api.github.com/repos/Homebrew/homebrew-core/actions/runs/19058874927/artifacts",
        per_page: 50, scopes: GitHub::CREATE_ISSUE_FORK_OR_PR_SCOPES,
      ).and_yield("artifacts" => [{
        "name"                 => "event_payload",
        "created_at"           => "2025-11-04T12:00:00Z",
        "archive_download_url" => "https://api.github.com/repos/Homebrew/homebrew-core/actions/artifacts/4457761305/zip",
      }])
    end

    it "fails to find a nonexistent workflow", :needs_network do
      expect do
        described_class.get_artifact_urls(
          described_class.get_workflow_run("Homebrew", "homebrew-core", "1"),
        )
      end.to raise_error(/No matching check suite found/)
    end

    it "fails to find artifacts that don't exist" do
      expect do
        described_class.get_artifact_urls(
          [check_suite, "Homebrew", "homebrew-core", "252626", "triage.yml",
           GitHub::CREATE_ISSUE_FORK_OR_PR_SCOPES, "false_artifact"],
        )
      end.to raise_error(/No artifacts with the pattern .+ were found/)
    end

    it "gets artifact URLs" do
      expect(described_class.get_artifact_urls(
               [check_suite, "Homebrew", "homebrew-core", "252626", "triage.yml",
                GitHub::CREATE_ISSUE_FORK_OR_PR_SCOPES, "event_payload"],
             )).to eq(["https://api.github.com/repos/Homebrew/homebrew-core/actions/artifacts/4457761305/zip"])
    end
  end

  describe "::pull_request_commits" do
    let(:hashes) do
      %w[
        188606a4a9587365d930b02c98ad6857b1d00150
        25a71fe1ea1558415d6496d23834dc70778ddee5
      ]
    end

    it "rejects a partial commit list when pagination ends early" do
      allow(GitHub::API).to receive(:open_rest)
        .and_return({ "commits_url" => "https://example.com/commits", "commits" => 2 }, [{ "sha" => "abc" }], [])

      expect { described_class.pull_request_commits("Homebrew", "brew", 1, per_page: 1) }
        .to raise_error(GitHub::API::Error, "Expected 2 commits but actually got 1!")
    end

    it "gets commit hashes for a pull request", :needs_network do
      expect(described_class.pull_request_commits("Homebrew", "legacy-homebrew", 50678)).to eq(hashes)
    end

    it "gets commit hashes for a paginated pull request API response", :needs_network do
      expect(described_class.pull_request_commits("Homebrew", "legacy-homebrew", 50678, per_page: 1)).to eq(hashes)
    end
  end
end
