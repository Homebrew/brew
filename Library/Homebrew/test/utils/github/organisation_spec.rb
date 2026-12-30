# typed: strict
# frozen_string_literal: true

require "utils/github"

RSpec.describe GitHub do
  describe "::organisation_repositories" do
    sig {
      params(name: String, pushed_at: String, created_at: String, archived_at: T.nilable(String))
        .returns(T::Hash[String, String])
    }
    def repository(name, pushed_at: "2024-06-01T00:00:00Z", created_at: "2020-01-01T00:00:00Z", archived_at: nil)
      repository = { "full_name" => "Homebrew/#{name}", "pushed_at" => pushed_at, "created_at" => created_at }
      repository["archived_at"] = archived_at if archived_at
      repository
    end

    sig { params(verbose: T::Boolean).returns(T::Array[String]) }
    def repositories_active_in_2024(verbose:)
      described_class.organisation_repositories("Homebrew", "2024-01-01", "2024-12-31", verbose)
    end

    before do
      repositories = [
        repository("active"),
        repository("stale", pushed_at: "2023-06-01T00:00:00Z"),
        repository("new", pushed_at: "2025-02-01T00:00:00Z", created_at: "2025-01-15T00:00:00Z"),
        repository("archived", pushed_at: "2023-11-01T00:00:00Z", archived_at: "2023-12-01T00:00:00Z"),
      ]
      [repositories, []].each.with_index(1) do |page_repositories, page|
        allow(GitHub::API).to receive(:open_rest)
          .with("https://api.github.com/orgs/Homebrew/repos?per_page=100&page=#{page}&type=sources", scopes: [])
          .and_return(page_repositories)
      end
    end

    it "returns the source repositories that were active in the period" do
      expect(repositories_active_in_2024(verbose: false)).to eq(["Homebrew/active"])
    end

    it "explains why it skips the other repositories when verbose" do
      expect { repositories_active_in_2024(verbose: true) }.to output(<<~EOS).to_stderr
        Warning: Repository Homebrew/stale not pushed from 2024-01-01 to 2024-12-31. Skipping.
        Warning: Repository Homebrew/new not created from 2024-01-01 to 2024-12-31. Skipping.
        Warning: Repository Homebrew/archived not pushed, archived from 2024-01-01 to 2024-12-31. Skipping.
      EOS
    end
  end
end
