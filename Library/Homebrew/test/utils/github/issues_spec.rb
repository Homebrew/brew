# typed: strict
# frozen_string_literal: true

require "utils/github"

RSpec.describe GitHub do
  describe "::issues" do
    it "lists a repository's issues with the given state and labels" do
      issue = { "title" => "Something is broken" }
      allow(GitHub::API).to receive(:open_rest)
        .with(URI("https://api.github.com/repos/Homebrew/brew/issues?state=open&labels=bug%2Chelp+wanted"))
        .and_return([issue])

      expect(described_class.issues(repo: "Homebrew/brew", state: "open", labels: "bug,help wanted")).to eq([issue])
    end
  end

  describe "::create_gist" do
    it "creates a gist with the requested visibility and returns its URL" do
      files = { "build.log" => { content: "Error" } }
      allow(GitHub::API).to receive(:open_rest).with(
        "https://api.github.com/gists",
        data:   { "public" => false, "files" => files, "description" => "Build log" },
        scopes: GitHub::CREATE_GIST_SCOPES,
      ).and_return("html_url" => "https://gist.github.com/1")

      expect(described_class.create_gist(files, "Build log", private: true)).to eq("https://gist.github.com/1")
    end
  end

  describe "::create_issue" do
    it "opens an issue and returns its URL" do
      allow(GitHub::API).to receive(:open_rest).with(
        "https://api.github.com/repos/Homebrew/brew/issues",
        data:   { "title" => "Title", "body" => "Body" },
        scopes: GitHub::CREATE_ISSUE_FORK_OR_PR_SCOPES,
      ).and_return("html_url" => "https://github.com/Homebrew/brew/issues/1")

      expect(described_class.create_issue("Homebrew/brew", "Title", "Body"))
        .to eq("https://github.com/Homebrew/brew/issues/1")
    end
  end

  describe "::issues_for_formula" do
    it "returns nothing without a tap to search", :aggregate_failures do
      expect(GitHub::API).not_to receive(:open_rest)

      expect(described_class.issues_for_formula("foo", tap: nil)).to eq([])
    end
  end

  describe "::print_pull_requests_matching" do
    sig { params(number: Integer).returns(String) }
    def listing(number) = "foo #{number} (https://github.com/Homebrew/homebrew-core/pull/#{number})"

    sig { params(search: String, states: T::Hash[Integer, String]).void }
    def stub_pull_requests(search, states)
      pull_requests = states.map do |number, state|
        { "title"    => "foo #{number}",
          "html_url" => "https://github.com/Homebrew/homebrew-core/pull/#{number}",
          "state"    => state }
      end
      allow(GitHub::API).to receive(:open_rest)
        .with(URI("https://api.github.com/search/issues?q=#{search}+type%3Apr+user%3AHomebrew&per_page=100"))
        .and_return("items" => pull_requests)
    end

    it "prints Homebrew's open pull requests before its closed ones" do
      stub_pull_requests("foo", { 1 => "closed", 2 => "open" })

      expect { described_class.print_pull_requests_matching("foo") }.to output(<<~EOS).to_stdout
        ==> Open pull requests
        #{listing(2)}

        ==> Closed pull requests
        #{listing(1)}
      EOS
    end

    it "prints at most twenty closed pull requests when only they are requested" do
      stub_pull_requests("foo+is%3Aclosed", (1..21).to_h { |number| [number, "closed"] })

      twenty_pull_requests = (1..20).map { |number| listing(number) }.join("\n")
      expect { described_class.print_pull_requests_matching("foo", "closed") }.to output(<<~EOS).to_stdout
        ==> Closed pull requests
        #{twenty_pull_requests}
        ...
      EOS
    end

    it "says when no pull requests match" do
      stub_pull_requests("foo", {})

      expect { described_class.print_pull_requests_matching("foo") }
        .to output("No pull requests found for \"foo\"\n").to_stdout
    end
  end
end
