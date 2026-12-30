# typed: strict
# frozen_string_literal: true

require "utils/github"

RSpec.describe GitHub do
  describe "::too_many_open_prs?" do
    sig {
      params(owners: T::Array[String], total_count: Integer, login: String, end_cursor: T.nilable(String))
        .returns(T::Hash[String, T::Hash[String, T.anything]])
    }
    def viewer(owners, total_count: owners.count, login: "alice", end_cursor: nil)
      {
        "viewer" => {
          "login"        => login,
          "pullRequests" => {
            "totalCount" => total_count,
            "nodes"      => owners.map { |owner| { "baseRepository" => { "owner" => { "login" => owner } } } },
            "pageInfo"   => { "hasNextPage" => !end_cursor.nil?, "endCursor" => end_cursor },
          },
        },
      }
    end

    sig { returns(T::Boolean) }
    def too_many_open_prs_after_blank_line?
      too_many_open_prs = T.let(false, T::Boolean)
      expect { too_many_open_prs = described_class.too_many_open_prs?(CoreTap.instance) }.to output("\n").to_stdout
      too_many_open_prs
    end

    it "does not limit unofficial taps or a missing tap", :aggregate_failures do
      expect(GitHub::API).not_to receive(:open_graphql)

      expect([nil, Tap.fetch("user", "repo")].map { |tap| described_class.too_many_open_prs?(tap) })
        .to eq([false, false])
    end

    it "does not limit BrewTestBot's autobump", :aggregate_failures do
      ENV["HOMEBREW_TEST_BOT_AUTOBUMP"] = "1"
      expect(GitHub::API).not_to receive(:open_graphql)

      expect(described_class.too_many_open_prs?(CoreTap.instance)).to be(false)
    end

    it "exits when the GitHub API is disabled" do
      ENV["HOMEBREW_NO_GITHUB_API"] = "1"

      expect { described_class.too_many_open_prs?(CoreTap.instance) }
        .to raise_error(SystemExit)
        .and output("Error: Cannot count PRs as `$HOMEBREW_NO_GITHUB_API` is set!\n").to_stderr
    end

    it "does not limit BrewTestBot" do
      allow(GitHub::API).to receive(:open_graphql)
        .and_return(viewer(["Homebrew"] * GitHub::MAXIMUM_OPEN_PRS, login: "BrewTestBot"))

      expect(too_many_open_prs_after_blank_line?).to be(false)
    end

    it "allows fewer open pull requests than the limit" do
      allow(GitHub::API).to receive(:open_graphql).and_return(viewer(["Homebrew"] * (GitHub::MAXIMUM_OPEN_PRS - 1)))

      expect(too_many_open_prs_after_blank_line?).to be(false)
    end

    it "refuses as many open pull requests to Homebrew as the limit" do
      allow(GitHub::API).to receive(:open_graphql).and_return(viewer(["homebrew"] * GitHub::MAXIMUM_OPEN_PRS))

      expect(too_many_open_prs_after_blank_line?).to be(true)
    end

    it "only counts open pull requests to Homebrew on every page" do
      allow(GitHub::API).to receive(:open_graphql)
        .with(anything, variables: {}, scopes: [], raise_errors: true)
        .and_return(viewer((["Homebrew"] * 10) + (["other"] * 10), total_count: 30, end_cursor: "cursor"))
      allow(GitHub::API).to receive(:open_graphql)
        .with(anything, variables: { after: "cursor" }, scopes: [], raise_errors: true)
        .and_return(viewer((["Homebrew"] * 4) + (["other"] * 6), total_count: 30))

      expect(too_many_open_prs_after_blank_line?).to be(false)
    end

    test_each_hash({
      "SAML enforcement" => "Resource protected by organization SAML enforcement. You must grant your token access.",
      "an IP allow list" => "The organization has an IP allow list enabled, and your IP address is not permitted " \
                            "to access this resource.",
    }) do |restriction, message|
      it "does not limit users blocked by #{restriction}" do
        allow(GitHub::API).to receive(:open_graphql).and_raise(GitHub::API::Error, message)

        expect(too_many_open_prs_after_blank_line?).to be(false)
      end
    end

    it "raises other errors" do
      allow(GitHub::API).to receive(:open_graphql).and_raise(GitHub::API::Error, "Server Error")

      expect { described_class.too_many_open_prs?(CoreTap.instance) }
        .to raise_error(GitHub::API::Error, "Server Error")
        .and output("\n").to_stdout
    end
  end

  describe "::search_approved_pull_requests_in_user_or_organisation" do
    sig { returns(T::Array[T::Hash[String, T.anything]]) }
    def approved_pull_requests
      described_class.search_approved_pull_requests_in_user_or_organisation(
        "Homebrew", "alice", from: "2024-01-01", to: "2024-12-31"
      )
    end

    it "searches the pull requests that a user approved in the period" do
      pull_request = { "title" => "foo 1.2.3" }
      allow(GitHub::API).to receive(:open_rest)
        .with(URI("https://api.github.com/search/issues?q=+created%3A2024-01-01..2024-12-31+is%3Apr+" \
                  "review%3Aapproved+user%3AHomebrew+reviewed-by%3Aalice&per_page=100"))
        .and_return("items" => [pull_request])

      expect(approved_pull_requests).to eq([pull_request])
    end

    it "warns and returns nothing when GitHub rejects the search", :aggregate_failures do
      allow(GitHub::API).to receive(:open_rest)
        .and_raise(GitHub::API::ValidationFailedError.new("Validation Failed", []))
      pull_requests = T.let(nil, T.nilable(T::Array[T::Hash[String, T.anything]]))

      expect { pull_requests = approved_pull_requests }.to output(<<~EOS).to_stderr
        Warning: Couldn't search GitHub for PRs reviewed by alice. Their profile might be private. Defaulting to 0.
      EOS
      expect(pull_requests).to eq([])
    end
  end
end
