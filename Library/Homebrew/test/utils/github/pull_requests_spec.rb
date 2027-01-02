# typed: strict
# frozen_string_literal: true

require "utils/github"

RSpec.describe GitHub do
  sig { returns(String) }
  def tap_remote_repo = "Homebrew/homebrew-core"

  sig { params(number: Integer).returns(String) }
  def pull_request_url(number) = "https://github.com/#{tap_remote_repo}/pull/#{number}"

  sig { params(number: Integer, title: String, state: String).returns(T::Hash[String, T.any(Integer, String)]) }
  def pull_request_node(number, title, state: "OPEN")
    { "number" => number, "title" => title, "url" => pull_request_url(number), "state" => state }
  end

  sig {
    params(nodes: T::Array[T::Hash[String, T.any(Integer, String)]], end_cursor: T.nilable(String))
      .returns(T::Hash[String, T.any(T::Array[T::Hash[String, T.any(Integer, String)]], T::Hash[String, T.anything])])
  }
  def page(nodes, end_cursor: nil)
    { "nodes" => nodes, "pageInfo" => { "hasNextPage" => !end_cursor.nil?, "endCursor" => end_cursor } }
  end

  sig { returns(GitHub::API::RateLimitExceededError) }
  def rate_limit_exceeded
    GitHub::API::RateLimitExceededError.new("API rate limit exceeded",
                                            reset: Time.now.to_i + 60, resource: "graphql", limit: 5000)
  end

  before do
    # Homebrew's CI sets this, which changes how open pull requests are fetched.
    ENV.delete("GITHUB_REPOSITORY_OWNER")
    allow(GitHub::API).to receive_messages(credentials: "github-token", credentials_type: :env_token)
  end

  describe "::pull_request_title_regex" do
    it "matches the name as a whole word in any case" do
      titles = ["foo 1.2.3", "Foo: update", "bar, foo", "foobar 1.2.3", "libfoo 1.2.3"]

      expect(titles.grep(described_class.pull_request_title_regex("foo")))
        .to eq(["foo 1.2.3", "Foo: update", "bar, foo"])
    end

    it "requires the version as a whole word after the name" do
      titles = ["foo 1.2.3", "foo: update to 1.2.3", "foo 1.2.30", "1.2.3 foo", "foo 1.2.4"]

      expect(titles.grep(described_class.pull_request_title_regex("foo", "1.2.3")))
        .to eq(["foo 1.2.3", "foo: update to 1.2.3"])
    end
  end

  describe "::fetch_pull_requests" do
    it "returns nothing when the GitHub API is disabled" do
      ENV["HOMEBREW_NO_GITHUB_API"] = "1"

      expect(described_class.fetch_pull_requests("foo", tap_remote_repo)).to eq([])
    end

    it "searches issues through the REST API for matching pull requests without credentials" do
      allow(GitHub::API).to receive(:credentials_type).and_return(:none)
      pull_request = { "html_url" => pull_request_url(1), "title" => "foo 1.2.3" }
      allow(GitHub::API).to receive(:open_rest)
        .with(URI("https://api.github.com/search/issues?q=is%3Apr+foo+1.2.3+repo%3AHomebrew%2Fhomebrew-core+" \
                  "state%3Aopen+in%3Atitle&per_page=100"))
        .and_return("items" => [
          pull_request,
          { "html_url" => "https://github.com/#{tap_remote_repo}/issues/2", "title" => "foo 1.2.3 does not build" },
          { "html_url" => pull_request_url(3), "title" => "foobar 1.2.3" },
        ])

      expect(described_class.fetch_pull_requests("foo", tap_remote_repo, state: "open", version: "1.2.3"))
        .to eq([pull_request])
    end

    it "filters the repository's open pull requests on Homebrew's CI" do
      ENV["GITHUB_REPOSITORY_OWNER"] = "Homebrew"
      allow(GitHub::API).to receive(:open_graphql)
        .with(a_string_including("pullRequests(states: $states"),
              variables: { owner: "Homebrew", repo: "homebrew-ci-open-prs", states: ["OPEN"] },
              scopes: [], raise_errors: true)
        .and_return("repository" => {
          "pullRequests" => page([{ "title" => "foo 1.2.3", "url" => pull_request_url(1) },
                                  { "title" => "bar 1.2.3", "url" => pull_request_url(2) }]),
        })

      expect(described_class.fetch_pull_requests("foo", "Homebrew/homebrew-ci-open-prs", state: "open"))
        .to eq([{ "title" => "foo 1.2.3", "html_url" => pull_request_url(1) }])
    end

    it "searches every page of pull request titles through GraphQL" do
      query = "is:pr foo 1.2.3 repo:#{tap_remote_repo} in:title state:closed"
      allow(GitHub::API).to receive(:open_graphql)
        .with(a_string_including("search(query: $query, type: ISSUE"),
              variables: { query: }, scopes: [], raise_errors: true)
        .and_return("search" => page([pull_request_node(1, "foo 1.2.3", state: "CLOSED"),
                                      pull_request_node(2, "foobar 1.2.3", state: "CLOSED")], end_cursor: "cursor"))
      allow(GitHub::API).to receive(:open_graphql)
        .with(anything, variables: { query:, after: "cursor" }, scopes: [], raise_errors: true)
        .and_return("search" => page([pull_request_node(3, "foo: update to 1.2.3", state: "MERGED")]))

      expect(described_class.fetch_pull_requests("foo", tap_remote_repo, state: "closed", version: "1.2.3")).to eq([
        { "number" => 1, "title" => "foo 1.2.3", "state" => "closed", "html_url" => pull_request_url(1) },
        { "number" => 3, "title" => "foo: update to 1.2.3", "state" => "merged", "html_url" => pull_request_url(3) },
      ])
    end

    it "warns and returns no pull requests when the rate limit is exceeded", :aggregate_failures do
      allow(GitHub::API).to receive(:open_graphql).and_raise(rate_limit_exceeded)
      pull_requests = T.let(nil, T.nilable(T::Array[T::Hash[String, T.anything]]))

      expect { pull_requests = described_class.fetch_pull_requests("foo", tap_remote_repo) }
        .to output(/\AWarning: GitHub API Error: API rate limit exceeded\nRate limit exceeded for graphql/).to_stderr
      expect(pull_requests).to eq([])
    end
  end

  describe "::fetch_open_pull_requests" do
    it "returns nothing without a tap remote repository" do
      expect(described_class.fetch_open_pull_requests("foo", "")).to eq([])
    end

    it "fetches a repository's open pull requests once and filters them by title", :aggregate_failures do
      expect(GitHub::API).to receive(:open_graphql).once.and_return("repository" => {
        "pullRequests" => page([{ "title" => "foo 1.2.3", "url" => pull_request_url(1) },
                                { "title" => "bar 4.5.6", "url" => pull_request_url(2) }]),
      })

      expect([
        described_class.fetch_open_pull_requests("foo", "Homebrew/homebrew-cached-open-prs", version: "1.2.3"),
        described_class.fetch_open_pull_requests("bar", "Homebrew/homebrew-cached-open-prs"),
      ]).to eq([
        [{ "title" => "foo 1.2.3", "html_url" => pull_request_url(1) }],
        [{ "title" => "bar 4.5.6", "html_url" => pull_request_url(2) }],
      ])
    end

    it "warns and returns no pull requests when the rate limit is exceeded", :aggregate_failures do
      allow(GitHub::API).to receive(:open_graphql).and_raise(rate_limit_exceeded)
      pull_requests = T.let(nil, T.nilable(T::Array[T::Hash[String, T.any(Integer, String)]]))

      expect { pull_requests = described_class.fetch_open_pull_requests("foo", "Homebrew/homebrew-rate-limited") }
        .to output(/\AWarning: GitHub API Error: API rate limit exceeded\nRate limit exceeded for graphql/).to_stderr
      expect(pull_requests).to eq([])
    end
  end

  describe "::check_for_duplicate_pull_requests" do
    sig { returns(String) }
    def file = "Formula/f/foo.rb"

    sig { returns(String) }
    def advice
      <<~EOS
        Only open a pull request manually if you're sure it isn't a duplicate.
        Explain why in the pull request description.
      EOS
    end

    before do
      allow(GitHub::API).to receive(:open_graphql).and_return("search" => page([pull_request_node(1, "foo 1.2.3")]))
      allow(GitHub::API).to receive(:open_rest).and_return([{ "filename" => file }], [])
    end

    it "does nothing when no matching pull request changes the file" do
      allow(GitHub::API).to receive(:open_rest).and_return([{ "filename" => "Formula/b/bar.rb" }], [])

      expect { described_class.check_for_duplicate_pull_requests("foo", tap_remote_repo, file:, strict: true) }
        .not_to output.to_stderr
    end

    it "exits listing the duplicates of a version in an official tap" do
      expect do
        described_class.check_for_duplicate_pull_requests("foo", tap_remote_repo,
                                                          file:, state: "closed", version: "1.2.3")
      end.to raise_error(SystemExit).and output(<<~EOS).to_stderr
        Error: These closed pull requests are duplicates:
        foo 1.2.3 #{pull_request_url(1)}
        #{advice}
      EOS
    end

    it "exits listing possible duplicates when strict" do
      expect do
        described_class.check_for_duplicate_pull_requests("foo", tap_remote_repo,
                                                          file:, official_tap: false, strict: true)
      end.to raise_error(SystemExit).and output(<<~EOS).to_stderr
        Error: These pull requests might be duplicates:
        foo 1.2.3 #{pull_request_url(1)}
        #{advice}
      EOS
    end

    it "only warns about duplicates in an unofficial tap" do
      expect do
        described_class.check_for_duplicate_pull_requests("foo", tap_remote_repo,
                                                          file:, version: "1.2.3", official_tap: false)
      end.to output(<<~EOS).to_stderr
        Warning: These pull requests are duplicates:
        foo 1.2.3 #{pull_request_url(1)}
      EOS
    end

    it "warns without listing the possible duplicates when quiet" do
      expect { described_class.check_for_duplicate_pull_requests("foo", tap_remote_repo, file:, quiet: true) }
        .to output(<<~EOS).to_stderr
          Warning: Found a possible duplicate pull request for foo.
          #{advice.chomp}
        EOS
    end

    it "warns listing the possible duplicates by default" do
      expect { described_class.check_for_duplicate_pull_requests("foo", tap_remote_repo, file:) }
        .to output(<<~EOS).to_stderr
          Warning: These pull requests might be duplicates:
          foo 1.2.3 #{pull_request_url(1)}
          #{advice}
        EOS
    end
  end
end
