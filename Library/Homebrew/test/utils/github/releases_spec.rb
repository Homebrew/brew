# typed: strict
# frozen_string_literal: true

require "utils/github"

RSpec.describe GitHub do
  sig { returns(String) }
  def releases_url = "https://api.github.com/repos/Homebrew/brew/releases"

  sig { returns(T::Hash[String, String]) }
  def release = { "tag_name" => "4.0.1" }

  describe "::get_release" do
    it "fetches the release for a tag" do
      allow(GitHub::API).to receive(:open_rest)
        .with("#{releases_url}/tags/4.0.1", request_method: :GET)
        .and_return(release)

      expect(described_class.get_release("Homebrew", "brew", "4.0.1")).to eq(release)
    end
  end

  describe "::get_latest_release" do
    it "fetches the latest release" do
      allow(GitHub::API).to receive(:open_rest)
        .with("#{releases_url}/latest", request_method: :GET)
        .and_return(release)

      expect(described_class.get_latest_release("Homebrew", "brew")).to eq(release)
    end
  end

  describe "::get_draft_release" do
    before do
      pages = [
        [{ "tag_name" => "4.0.1", "draft" => false }, { "tag_name" => "4.0.0", "draft" => true }],
        [{ "tag_name" => "4.0.1", "draft" => true }],
        [],
      ]
      pages.each.with_index(1) do |releases, page|
        allow(GitHub::API).to receive(:open_rest)
          .with("#{releases_url}?per_page=100&page=#{page}&", scopes: [])
          .and_return(releases)
      end
    end

    it "finds the draft release for a tag on any page" do
      expect(described_class.get_draft_release("Homebrew", "brew", "4.0.1"))
        .to eq("tag_name" => "4.0.1", "draft" => true)
    end

    it "returns nothing without a draft release for the tag" do
      expect(described_class.get_draft_release("Homebrew", "brew", "4.1.0")).to be_nil
    end
  end

  describe "::generate_release_notes" do
    sig { returns(T::Hash[String, String]) }
    def notes = { "body" => "What's Changed" }

    it "generates notes for the changes since a previous tag" do
      allow(GitHub::API).to receive(:open_rest).with(
        "#{releases_url}/generate-notes",
        data:           { tag_name: "4.0.1", previous_tag_name: "4.0.0" },
        request_method: :POST,
        scopes:         GitHub::CREATE_ISSUE_FORK_OR_PR_SCOPES,
      ).and_return(notes)

      expect(described_class.generate_release_notes("Homebrew", "brew", "4.0.1", previous_tag: "4.0.0")).to eq(notes)
    end

    it "lets GitHub choose the previous tag when none is given" do
      allow(GitHub::API).to receive(:open_rest).with(
        "#{releases_url}/generate-notes",
        data:           { tag_name: "4.0.1" },
        request_method: :POST,
        scopes:         GitHub::CREATE_ISSUE_FORK_OR_PR_SCOPES,
      ).and_return(notes)

      expect(described_class.generate_release_notes("Homebrew", "brew", "4.0.1")).to eq(notes)
    end
  end

  describe "::create_or_update_release" do
    it "creates a published release named after its tag" do
      allow(GitHub::API).to receive(:open_rest).with(
        releases_url,
        data:           { tag_name: "4.0.1", name: "4.0.1", draft: false },
        request_method: :POST,
        scopes:         GitHub::CREATE_ISSUE_FORK_OR_PR_SCOPES,
      ).and_return(release)

      expect(described_class.create_or_update_release("Homebrew", "brew", "4.0.1")).to eq(release)
    end

    it "updates an existing release with the given name, body and draft state" do
      allow(GitHub::API).to receive(:open_rest).with(
        "#{releases_url}/123",
        data:           { tag_name: "4.0.1", name: "Homebrew 4.0.1", draft: true, body: "What's Changed" },
        request_method: :PATCH,
        scopes:         GitHub::CREATE_ISSUE_FORK_OR_PR_SCOPES,
      ).and_return(release)

      expect(described_class.create_or_update_release("Homebrew", "brew", "4.0.1", id: "123", name: "Homebrew 4.0.1",
                                                      body: "What's Changed", draft: true)).to eq(release)
    end
  end

  describe "::upload_release_asset" do
    it "uploads the local file to the release under the remote name" do
      expect(GitHub::API).to receive(:open_rest).with(
        "https://uploads.github.com/repos/Homebrew/brew/releases/123/assets?name=Homebrew-4.0.1.pkg",
        data_binary_path: "/tmp/Homebrew.pkg",
        request_method:   :POST,
        scopes:           GitHub::CREATE_ISSUE_FORK_OR_PR_SCOPES,
      )

      described_class.upload_release_asset("Homebrew", "brew", 123,
                                           local_file: "/tmp/Homebrew.pkg", remote_file: "Homebrew-4.0.1.pkg")
    end
  end
end
