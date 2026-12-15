# typed: true
# frozen_string_literal: true

require "livecheck/strategy"

RSpec.describe Homebrew::Livecheck::Strategy::GithubReleases do
  subject(:github_releases) { described_class }

  let(:github_urls) do
    {
      release_asset:     "https://github.com/abc/def/releases/download/1.2.3/ghi-1.2.3.tar.gz",
      short_tag_archive: "https://github.com/abc/def/archive/v1.2.3.tar.gz",
      long_tag_archive:  "https://github.com/abc/def/archive/refs/tags/1.2.3.tar.gz",
      repository_upload: "https://github.com/downloads/abc/def/ghi-1.2.3.tar.gz",
      brew_tag_archive:  "https://github.com/Homebrew/brew/archive/1.2.3.tar.gz",
    }
  end
  let(:generated) do
    data = {
      def_rest:  {
        url:        "https://api.github.com/repos/abc/def/releases",
        username:   "abc",
        repository: "def",
      },
      brew_rest: {
        url:        "https://api.github.com/repos/Homebrew/brew/releases",
        username:   "Homebrew",
        repository: "brew",
      },
    }

    graphql_url = "https://api.github.com/graphql"
    data[:def_graphql] = data[:def_rest].merge({ url: graphql_url })
    data[:brew_graphql] = data[:brew_rest].merge({ url: graphql_url })
    data
  end
  # For the sake of brevity, this is a limited subset of the information found
  # in release objects in a response from the GitHub API. Some of these objects
  # are somewhat representative of real world scenarios but others are
  # contrived examples for the sake of exercising code paths.
  let(:content) do
    <<~JSON
      [
        {
          "tag_name": "v1.2.3",
          "draft": false,
          "prerelease": false
        },
        {
          "tag_name": "1.2.2",
          "draft": false,
          "prerelease": false
        },
        {
          "tag_name": "no-version-tag",
          "draft": false,
          "prerelease": false
        },
        {
          "tag_name": "v1.1.2",
          "draft": false,
          "prerelease": true
        },
        {
          "tag_name": "v1.1.1",
          "draft": true,
          "prerelease": false
        },
        {
          "tag_name": "v1.1.0",
          "draft": true,
          "prerelease": true
        },
        {
          "tag_name": null,
          "draft": false,
          "prerelease": false
        }
      ]
    JSON
  end
  let(:matches) { ["1.2.3", "1.2.2"] }

  def regex = Homebrew::Livecheck::Strategy::GithubReleases::DEFAULT_REGEX

  describe "::match?" do
    it "returns true for a GitHub release artifact URL" do
      expect(github_releases.match?(github_urls[:release_asset])).to be true
    end

    test_each([:short_tag_archive, :long_tag_archive]) do |type|
      it "returns true for a GitHub tag archive URL (#{type})" do
        expect(github_releases.match?(github_urls[type])).to be(true)
      end
    end

    it "returns true for a GitHub repository upload URL" do
      expect(github_releases.match?(github_urls[:repository_upload])).to be true
    end

    it "returns false for a non-GitHub URL" do
      expect(github_releases.match?("https://brew.sh/test")).to be false
    end
  end

  describe "::has_github_credentials?" do
    it "caches the result when credentials are unavailable" do
      expect(GitHub::API).to receive(:credentials).once.and_return(nil)

      2.times { github_releases.github_credentials? }
    end
  end

  describe "::generate_input_values" do
    it "returns a hash containing a url and regex for a GitHub release artifact URL" do
      expect(github_releases.generate_input_values(github_urls[:release_asset])).to eq(generated[:def_rest])
    end

    it "returns a hash containing a url and regex for a GitHub tag archive URL" do
      expect([
        github_releases.generate_input_values(github_urls[:short_tag_archive]),
        github_releases.generate_input_values(github_urls[:long_tag_archive]),
      ]).to all(eq(generated[:def_rest]))
    end

    it "returns a hash containing a url and regex for a GitHub repository upload URL" do
      expect(github_releases.generate_input_values(github_urls[:repository_upload])).to eq(generated[:def_rest])
    end

    it "returns a hash containing a REST API url when it should be used" do
      expect(github_releases.generate_input_values(github_urls[:release_asset], fetch_type: :rest_api))
        .to eq(generated[:def_rest])
    end

    it "returns a hash containing a GraphQL API url when REST should not be used" do
      expect(github_releases.generate_input_values(github_urls[:release_asset], fetch_type: :graphql_api))
        .to eq(generated[:def_graphql])
    end

    it "raises an error for an unrecognized `fetch_type`" do
      expect { github_releases.generate_input_values(github_urls[:release_asset], fetch_type: :unknown) }
        .to raise_error(ArgumentError, "Unrecognized `fetch_type` argument")
    end

    it "returns an empty hash for a non-GitHub URL" do
      expect(github_releases.generate_input_values("https://brew.sh/test")).to eq({})
    end
  end

  describe "::versions_from_content" do
    it "returns an empty array if content is blank" do
      expect([github_releases.versions_from_content("", regex), github_releases.versions_from_content("[]", regex)])
        .to all(eq([]))
    end

    it "returns an array of version strings when given content" do
      expect(github_releases.versions_from_content(content, regex)).to eq(matches)
    end

    it "wraps the version returned by a block in an array" do
      # Returning a string from block
      expect(github_releases.versions_from_content(content, regex) { "1.2.3" }).to eq(["1.2.3"])
    end

    it "skips drafts and prereleases in the block" do
      # Returning an array of strings from block
      expect(github_releases.versions_from_content(content, regex) do |json, regex|
        json.reject { |release| release["draft"] || release["prerelease"] }
            .map { |release| release["tag_name"]&.[](regex, 1) }
      end).to eq(matches)
    end

    it "allows a nil return from a block" do
      expect(github_releases.versions_from_content(content, regex) { next }).to eq([])
    end

    it "errors on an invalid return type from a block" do
      expect { github_releases.versions_from_content(content, regex) { 123 } }
        .to raise_error(TypeError, Homebrew::Livecheck::Strategy::INVALID_BLOCK_RETURN_VALUE_MSG)
    end
  end

  describe "::find_versions" do
    subject(:match_data) do
      base = {
        matches: matches.to_h { |v| [v, Version.new(v)] },
        regex:,
        url:     generated[:brew_rest][:url],
      }

      {
        fetched_rest:    base.merge({ content: }),
        fetched_graphql: base.merge({
          url:     generated[:brew_graphql][:url],
          content:,
        }),
        cached:          base.merge({ cached: true }),
        cached_default:  base.merge({ matches: {}, cached: true }),
      }
    end

    it "finds versions in content fetched from the REST API" do
      allow(GitHub::API).to receive_messages(credentials: nil, open_rest: content)

      expect(github_releases.find_versions(url: github_urls[:brew_tag_archive]))
        .to eq(match_data[:fetched_rest])
    end

    it "uses the REST API when a `strategy` block is provided" do
      allow(GitHub::API).to receive_messages(credentials: "token", open_rest: content)

      expect(github_releases.find_versions(url: github_urls[:brew_tag_archive]) { matches })
        .to eq(match_data[:fetched_rest])
    end

    it "finds versions in content fetched from the GraphQL API" do
      graphql_response = {
        "repository" => {
          "releases" => {
            "nodes" => [
              {
                "tagName"      => "v1.2.3",
                "isDraft"      => false,
                "isPrerelease" => false,
              },
              {
                "tagName"      => "1.2.2",
                "isDraft"      => false,
                "isPrerelease" => false,
              },
              {
                "tagName"      => "no-version-tag",
                "isDraft"      => false,
                "isPrerelease" => false,
              },
              {
                "tagName"      => "v1.1.2",
                "isDraft"      => false,
                "isPrerelease" => true,
              },
              {
                "tagName"      => "v1.1.1",
                "isDraft"      => true,
                "isPrerelease" => false,
              },
              {
                "tagName"      => "v1.1.0",
                "isDraft"      => true,
                "isPrerelease" => true,
              },
              {
                "tagName"      => nil,
                "isDraft"      => false,
                "isPrerelease" => false,
              },
            ],
          },
        },
      }
      allow(GitHub::API).to receive_messages(credentials: "token", open_graphql: graphql_response)

      expect(github_releases.find_versions(url: github_urls[:brew_tag_archive]))
        .to eq(match_data[:fetched_graphql])
    end

    it "returns no matches from the GraphQL API when the repository has no releases" do
      allow(GitHub::API).to receive_messages(
        credentials:  "token",
        open_graphql: { "repository" => { "releases" => { "nodes" => [] } } },
      )

      expect(github_releases.find_versions(url: github_urls[:brew_tag_archive]))
        .to eq(match_data[:fetched_graphql].merge({ matches: {}, content: nil }))
    end

    it "returns no matches from the GraphQL API when there is no content" do
      allow(GitHub::API).to receive_messages(credentials: "token", open_graphql: nil)

      expect(github_releases.find_versions(url: github_urls[:brew_tag_archive]))
        .to eq(match_data[:fetched_graphql].merge({ matches: {}, content: nil }))
    end

    it "finds versions in provided content" do
      allow(GitHub::API).to receive(:credentials).and_return(nil)

      expect(github_releases.find_versions(url: github_urls[:brew_tag_archive], content:))
        .to eq(match_data[:cached])
    end

    context "with a strategy block" do
      subject(:brew_regex) { /^v?(\d+(?:\.\d+)+)$/i }

      let(:matched_versions) do
        allow(GitHub::API).to receive(:credentials).and_return(nil)

        # This `strategy` block is unnecessary but it's intended to test using a
        # regex in a `strategy` block.
        github_releases.find_versions(
          url:     github_urls[:brew_tag_archive],
          regex:   brew_regex,
          content:,
        ) do |json, regex|
          json.map do |release|
            next if release["draft"] || release["prerelease"]

            match = release["tag_name"]&.match(regex)
            next if match.blank?

            match[1]
          end
        end
      end

      it "finds versions in provided content" do
        expect(matched_versions).to eq(match_data[:cached].merge({
          matches: ["1.2.3", "1.2.2"].to_h { |v| [v, Version.new(v)] },
          regex:   brew_regex,
        }))
      end
    end

    it "raises an error when `HOMEBREW_NO_GITHUB_API` is set and an API request would be made" do
      ENV["HOMEBREW_NO_GITHUB_API"] = "1"

      expect { github_releases.find_versions(url: github_urls[:brew_tag_archive]) }
        .to raise_error(RuntimeError, "GithubReleases cannot be used when `HOMEBREW_NO_GITHUB_API` is set")
    end

    it "returns default match_data when url is blank" do
      expect(github_releases.find_versions(url: ""))
        .to eq({ matches: {}, regex: Homebrew::Livecheck::Strategy::GithubReleases::DEFAULT_REGEX, url: "" })
    end

    it "returns default match_data when content is blank" do
      allow(GitHub::API).to receive(:credentials).and_return(nil)

      expect(github_releases.find_versions(url: github_urls[:brew_tag_archive], content: ""))
        .to eq(match_data[:cached_default])
    end
  end
end
