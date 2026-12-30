# typed: strict
# frozen_string_literal: true

require "utils/github"

RSpec.describe GitHub do
  sig { returns(String) }
  def commit = "0123456789abcdef0123456789abcdef01234567"

  sig { params(stdout: String, success: T::Boolean).returns(SystemCommand::Result) }
  def curl_result(stdout, success: true)
    instance_double(SystemCommand::Result, stdout:, status: instance_double(Process::Status, success?: success))
  end

  sig { params(ref: String, stdout: String, success: T::Boolean).void }
  def stub_commit_request(ref, stdout, success: true)
    allow(Utils::Curl).to receive(:curl_output)
      .with(any_args, "https://api.github.com/repos/Homebrew/brew/commits/#{ref}", secrets: ["github-token"])
      .and_return(curl_result(stdout, success:))
  end

  before do
    allow(GitHub::API).to receive(:credentials).and_return("github-token")
  end

  describe "::get_pull_request_changed_files" do
    it "collects the changed files from every page" do
      files_url = "https://api.github.com/repos/Homebrew/homebrew-core/pulls/123/files"
      pages = [[{ "filename" => "Formula/f/foo.rb" }], [{ "filename" => "Formula/b/bar.rb" }], []]
      pages.each.with_index(1) do |files, page|
        allow(GitHub::API).to receive(:open_rest)
          .with("#{files_url}?per_page=100&page=#{page}&", scopes: [])
          .and_return(files)
      end

      expect(described_class.get_pull_request_changed_files("Homebrew/homebrew-core", 123)).to eq(pages.flatten)
    end
  end

  describe "::pull_request_labels" do
    it "returns the names of a pull request's labels" do
      allow(GitHub::API).to receive(:open_rest)
        .with(described_class.url_to("repos", "Homebrew", "brew", "pulls", 123))
        .and_return("labels" => [{ "name" => "CI-syntax-only" }, { "name" => "bug" }])

      expect(described_class.pull_request_labels("Homebrew", "brew", 123)).to eq(["CI-syntax-only", "bug"])
    end
  end

  describe "::last_commit" do
    sig { returns(Version) }
    let(:version) { Version.new("HEAD") }

    sig { params(length: T.nilable(Integer)).returns(T.nilable(String)) }
    def last_commit(length: nil) = described_class.last_commit("Homebrew", "brew", "main", version, length:)

    it "returns nothing when the GitHub API is disabled" do
      ENV["HOMEBREW_NO_GITHUB_API"] = "1"

      expect(last_commit).to be_nil
    end

    it "records the commit from the ETag of an authenticated request on the version", :aggregate_failures do
      allow(Utils::Curl).to receive(:curl_output).with(
        "--silent", "--head", "--location", "--header", "Accept: application/vnd.github.sha",
        "--header", "Authorization: token github-token",
        "https://api.github.com/repos/Homebrew/brew/commits/main", secrets: ["github-token"]
      ).and_return(curl_result("HTTP/2 200\r\netag: \"#{commit}\"\r\n"))

      expect(last_commit).to eq(commit)
      expect(version.to_s).to eq("HEAD-#{commit}")
    end

    it "returns nothing when the request fails" do
      stub_commit_request("main", "etag: \"#{commit}\"\r\n", success: false)

      expect(last_commit).to be_nil
    end

    it "returns nothing without an ETag" do
      stub_commit_request("main", "HTTP/2 200\r\n")

      expect(last_commit).to be_nil
    end

    context "with a commit length" do
      before do
        stub_commit_request("main", "etag: \"#{commit}\"\r\n")
      end

      it "returns nothing when the commit is shorter" do
        expect(last_commit(length: commit.length + 1)).to be_nil
      end

      it "shortens a commit that stays unique", :aggregate_failures do
        stub_commit_request("0123456", "200")

        expect(last_commit(length: 7)).to eq("0123456")
        expect(version.to_s).to eq("HEAD-0123456")
      end

      it "returns nothing when the shortened commit is ambiguous" do
        stub_commit_request("0123456", "422")

        expect(last_commit(length: 7)).to be_nil
      end
    end
  end

  describe "::multiple_short_commits_exist?" do
    it "reports a single commit when the GitHub API is disabled" do
      ENV["HOMEBREW_NO_GITHUB_API"] = "1"

      expect(described_class.multiple_short_commits_exist?("Homebrew", "brew", "0123456")).to be(false)
    end

    it "only reports a single commit for a successful request with a 200 status" do
      responses = [curl_result("200"), curl_result("422"), curl_result(""), curl_result("200", success: false)]
      allow(Utils::Curl).to receive(:curl_output).and_return(*responses)

      expect(responses.map { described_class.multiple_short_commits_exist?("Homebrew", "brew", "0123456") })
        .to eq([false, true, true, true])
    end
  end
end
