# typed: strict
# frozen_string_literal: true

require "github_releases"

RSpec.describe GitHubReleases do
  describe "#upload_bottles" do
    sig {
      params(name: String, root_url: String, tags: T::Array[String])
        .returns(T::Hash[String, T::Hash[String, T.any(String, T::Hash[String, T::Hash[String, String]])]])
    }
    def bottle(name, root_url: "https://github.com/homebrew/homebrew-core/releases/download/test", tags: ["arm64"])
      files = tags.to_h do |tag|
        [tag, {
          "filename"       => "#{name}-#{tag}.bottle.tar.gz",
          "local_filename" => "#{name}-#{tag}.local.bottle.tar.gz",
        }]
      end
      { "bottle" => { "root_url" => root_url, "tags" => files } }
    end

    sig { void }
    def stub_existing_draft
      allow(GitHub).to receive(:get_release).and_raise(GitHub::API::HTTPNotFoundError.new("not found"))
      allow(GitHub).to receive(:create_or_update_release)
        .with("homebrew", "homebrew-core", "test", draft: true)
        .and_raise(GitHub::API::Error.new("tag_name already exists"))
    end

    context "with multiple formulae and architectures" do
      sig { returns(GitHubReleases) }
      subject(:github_releases) { described_class.new }

      sig { returns(T::Array[String]) }
      let(:events) { [] }

      before do
        allow(GitHub).to receive(:get_release).and_return({ "id" => 123 })
        allow(GitHub).to receive(:upload_release_asset) do |_, _, _, local_file:, remote_file:|
          events << "Uploaded #{remote_file} from #{local_file}"
        end
        allow(github_releases).to receive(:ohai) { |message| events << message }
      end

      it "reports progress when uploading many bottles", :aggregate_failures do
        bottles_hash = %w[foo bar baz].to_h { |name| [name, bottle(name, tags: %w[arm64 x86_64])] }
        expect(GitHub).not_to receive(:create_or_update_release)
        github_releases.upload_bottles(bottles_hash)
        expect(events).to eq([
          "Uploaded foo-arm64.bottle.tar.gz from foo-arm64.local.bottle.tar.gz",
          "Uploaded foo-x86_64.bottle.tar.gz from foo-x86_64.local.bottle.tar.gz",
          "Upload progress: 1 formula(e) uploaded, 2 remaining",
          "Uploaded bar-arm64.bottle.tar.gz from bar-arm64.local.bottle.tar.gz",
          "Uploaded bar-x86_64.bottle.tar.gz from bar-x86_64.local.bottle.tar.gz",
          "Upload progress: 2 formula(e) uploaded, 1 remaining",
          "Uploaded baz-arm64.bottle.tar.gz from baz-arm64.local.bottle.tar.gz",
          "Uploaded baz-x86_64.bottle.tar.gz from baz-x86_64.local.bottle.tar.gz",
          "Upload progress: 3 formula(e) uploaded, 0 remaining",
        ])
      end
    end

    context "when uploading fewer than three bottles" do
      sig { returns(T::Array[String]) }
      let(:events) do
        events = []
        bottles_hash = %w[foo bar].to_h { |name| [name, bottle(name)] }
        allow(GitHub).to receive(:get_release).and_return({ "id" => 123 })
        allow(GitHub).to receive(:upload_release_asset) do |_, _, _, local_file:, remote_file:|
          events << "Uploaded #{remote_file} from #{local_file}"
        end
        github_releases = described_class.new
        allow(github_releases).to receive(:ohai) { |message| events << message }

        github_releases.upload_bottles(bottles_hash)
        events
      end

      it "does not report progress" do
        expect(events).to eq([
          "Uploaded foo-arm64.bottle.tar.gz from foo-arm64.local.bottle.tar.gz",
          "Uploaded bar-arm64.bottle.tar.gz from bar-arm64.local.bottle.tar.gz",
        ])
      end
    end

    context "with a shared release" do
      sig { returns(T::Array[T.any(String, [String, String, String, T::Hash[Symbol, T.any(Integer, T::Boolean)]])]) }
      let(:events) do
        events = []
        bottles_hash = {
          "foo" => "https://github.com/homebrew/homebrew-core/releases/download/test",
          "bar" => "https://github.com/Homebrew/Homebrew-Core/releases/download/test",
        }.to_h { |formula_name, root_url| [formula_name, bottle(formula_name, root_url:)] }
        allow(GitHub).to receive(:get_release).and_raise(GitHub::API::HTTPNotFoundError.new("not found"))
        allow(GitHub).to receive(:create_or_update_release) do |user, repo, tag, **kwargs|
          events << [user, repo, tag, kwargs]
          { "id" => 123 }
        end
        allow(GitHub).to receive(:upload_release_asset) do |_, _, _, local_file:, remote_file:|
          events << "Uploaded #{remote_file} from #{local_file}"
        end

        described_class.new.upload_bottles(bottles_hash)
        events
      end

      it "uploads all formula bottles before publishing" do
        expect(events).to eq([
          ["homebrew", "homebrew-core", "test", { draft: true }],
          "Uploaded foo-arm64.bottle.tar.gz from foo-arm64.local.bottle.tar.gz",
          "Uploaded bar-arm64.bottle.tar.gz from bar-arm64.local.bottle.tar.gz",
          ["homebrew", "homebrew-core", "test", { id: 123, draft: false }],
        ])
      end
    end

    context "when creating a new release fails" do
      sig { returns(T::Array[String]) }
      let(:events) do
        events = []
        bottles_hash = { "foo" => bottle("foo") }
        draft_release = { "id" => 456, "draft" => true }
        stub_existing_draft
        allow(GitHub).to receive(:create_or_update_release)
          .with("homebrew", "homebrew-core", "test", id: 456, draft: false)
          .and_return(draft_release)
        allow(GitHub).to receive(:get_draft_release).and_return(draft_release)
        allow(GitHub).to receive(:upload_release_asset) do |_, _, release_id, local_file:, remote_file:|
          events << "Uploaded #{remote_file} from #{local_file} to release #{release_id}"
        end
        github_releases = described_class.new
        allow(github_releases).to receive(:ohai) { |message| events << message }

        github_releases.upload_bottles(bottles_hash)
        events
      end

      it "reuses a leftover draft release" do
        expect(events).to eq(["Uploaded foo-arm64.bottle.tar.gz from foo-arm64.local.bottle.tar.gz " \
                              "to release 456"])
      end
    end

    context "when a later formula upload fails" do
      before do
        allow(GitHub).to receive(:get_release).and_raise(GitHub::API::HTTPNotFoundError.new("not found"))
        allow(GitHub).to receive(:create_or_update_release).with("homebrew", "homebrew-core", "test", draft: true)
                                                           .and_return({ "id" => 123 })
      end

      it "keeps a shared release in draft" do
        allow(GitHub).to receive(:upload_release_asset) do |_, _, _, remote_file:, **|
          raise GitHub::API::Error, "upload failed" if remote_file == "bar-arm64.bottle.tar.gz"
        end

        expect { described_class.new.upload_bottles({ "foo" => bottle("foo"), "bar" => bottle("bar") }) }
          .to raise_error(GitHub::API::Error, "upload failed")
      end
    end

    context "with different repositories or tags separate" do
      sig { returns(T::Array[T::Array[T.any(String, Integer, T::Hash[Symbol, T.any(Integer, T::Boolean)])]]) }
      let(:events) do
        events = []
        bottles_hash = {
          "foo" => "https://github.com/homebrew/homebrew-core/releases/download/test",
          "bar" => "https://github.com/homebrew/homebrew-core/releases/download/Test",
          "baz" => "https://github.com/homebrew/homebrew-other/releases/download/test",
          "qux" => "https://github.com/homebrew/homebrew-core/releases/download/test",
        }.to_h { |formula_name, root_url| [formula_name, bottle(formula_name, root_url:)] }
        release_ids = {
          ["homebrew-core", "test"]  => 123,
          ["homebrew-core", "Test"]  => 456,
          ["homebrew-other", "test"] => 789,
        }
        allow(GitHub).to receive(:get_release).and_raise(GitHub::API::HTTPNotFoundError.new("not found"))
        allow(GitHub).to receive(:create_or_update_release) do |user, repo, tag, **kwargs|
          events << [user, repo, tag, kwargs]
          { "id" => release_ids.fetch([repo, tag]) }
        end
        allow(GitHub).to receive(:upload_release_asset) do |_, _, release_id, remote_file:, **|
          events << [remote_file, release_id]
        end

        described_class.new.upload_bottles(bottles_hash)
        events
      end

      it "keeps releases" do
        expect(events).to eq([
          ["homebrew", "homebrew-core", "test", { draft: true }],
          ["foo-arm64.bottle.tar.gz", 123],
          ["qux-arm64.bottle.tar.gz", 123],
          ["homebrew", "homebrew-core", "test", { id: 123, draft: false }],
          ["homebrew", "homebrew-core", "Test", { draft: true }],
          ["bar-arm64.bottle.tar.gz", 456],
          ["homebrew", "homebrew-core", "Test", { id: 456, draft: false }],
          ["homebrew", "homebrew-other", "test", { draft: true }],
          ["baz-arm64.bottle.tar.gz", 789],
          ["homebrew", "homebrew-other", "test", { id: 789, draft: false }],
        ])
      end
    end

    context "when a shared draft upload fails partway through" do
      sig {
        returns(
          T::Hash[String, T::Hash[String, T::Hash[String, T.any(String, T::Hash[String, T::Hash[String, String]])]]],
        )
      }
      def local_bottles
        directory = mktmpdir
        %w[foo bar].to_h do |formula_name|
          local_file = directory/"#{formula_name}.bottle.tar.gz"
          local_file.write("bottle")
          [formula_name, {
            "bottle" => {
              "root_url" => "https://github.com/homebrew/homebrew-core/releases/download/test",
              "tags"     => {
                "arm64" => {
                  "filename"       => "#{formula_name}.bottle.tar.gz",
                  "local_filename" => local_file.to_s,
                },
              },
            },
          }]
        end
      end

      sig {
        returns(T::Array[T.any(String, [String, T::Hash[Symbol, T.any(T::Hash[String, String], Symbol, T::Array[String])]])])
      }
      subject(:events) { [] }

      sig { returns(T::Array[T::Hash[String, T.any(Integer, String)]]) }
      let(:assets) { [{ "id" => 999, "name" => "notes.txt" }] }

      before do
        draft_release = { "id" => 456, "draft" => true, "assets" => assets }
        upload_attempts = Hash.new(0)
        stub_existing_draft
        allow(GitHub).to receive(:create_or_update_release)
          .with("homebrew", "homebrew-core", "test", id: 456, draft: false) do
            events << "publish release"
            draft_release
          end
        allow(GitHub).to receive(:get_draft_release).and_return(draft_release)
        allow(GitHub).to receive(:upload_release_asset) do |_, _, _, remote_file:, **|
          if assets.any? { |asset| asset.fetch("name") == remote_file }
            raise GitHub::API::ValidationFailedError.new("Validation Failed", ["already_exists"])
          end

          upload_attempts[remote_file] += 1
          upload_failed = remote_file == "bar.bottle.tar.gz" && upload_attempts[remote_file] == 1
          foo_asset = remote_file == "foo.bottle.tar.gz"
          assets << {
            "id"    => (foo_asset ? 100 : 200) + upload_attempts[remote_file],
            "name"  => remote_file,
            "state" => upload_failed ? "starter" : "uploaded",
          }
          events << "upload #{remote_file}"
          raise GitHub::API::Error, "upload failed" if upload_failed
        end
        allow(GitHub::API).to receive(:open_rest) do |url, **options|
          events << [url, options]
          assets.reject! { |asset| url.end_with?("/#{asset.fetch("id")}") }
        end
      end

      it "leaves a failed upload in the draft" do
        expect do
          described_class.new.upload_bottles(local_bottles)
        end.to raise_error(GitHub::API::Error, "upload failed")
          .and change(assets, :last).to(include("name" => "bar.bottle.tar.gz", "state" => "starter"))
      end

      it "retries a partially uploaded shared draft without losing other assets", :aggregate_failures do
        bottles_hash = local_bottles
        expect { described_class.new.upload_bottles(bottles_hash) }
          .to raise_error(GitHub::API::Error) { |error| events << error.message }
        described_class.new.upload_bottles(bottles_hash)

        expect([events, assets.map { |asset| asset.fetch("name") }]).to eq([
          [
            "upload foo.bottle.tar.gz",
            "upload bar.bottle.tar.gz",
            "upload failed",
            ["https://api.github.com/repos/homebrew/homebrew-core/releases/assets/101",
             { data: {}, request_method: :DELETE, scopes: ["repo"] }],
            "upload foo.bottle.tar.gz",
            ["https://api.github.com/repos/homebrew/homebrew-core/releases/assets/201",
             { data: {}, request_method: :DELETE, scopes: ["repo"] }],
            "upload bar.bottle.tar.gz",
            "publish release",
          ],
          ["notes.txt", "foo.bottle.tar.gz", "bar.bottle.tar.gz"],
        ])
      end
    end

    context "with a published release" do
      before do
        allow(GitHub).to receive(:get_release).and_return({
          "id"     => 456,
          "draft"  => false,
          "assets" => [{ "id" => 101, "name" => "foo.bottle.tar.gz" }],
        })
        allow(GitHub).to receive(:upload_release_asset)
          .and_raise(GitHub::API::ValidationFailedError.new("Validation Failed", ["already_exists"]))
        allow(GitHub::API).to receive(:open_rest).and_raise("Published assets must not be deleted")
      end

      it "does not replace assets" do
        bottles_hash = {
          "foo" => {
            "bottle" => {
              "root_url" => "https://github.com/homebrew/homebrew-core/releases/download/test",
              "tags"     => {
                "arm64" => {
                  "filename"       => "foo.bottle.tar.gz",
                  "local_filename" => "foo.bottle.tar.gz",
                },
              },
            },
          },
        }
        expect { described_class.new.upload_bottles(bottles_hash) }
          .to raise_error(GitHub::API::ValidationFailedError, /already_exists/)
      end
    end

    context "when its replacement file is missing" do
      before do
        allow(GitHub).to receive(:get_release).and_raise(GitHub::API::HTTPNotFoundError.new("not found"))
        allow(GitHub).to receive(:create_or_update_release)
          .and_raise(GitHub::API::Error.new("tag_name already exists"))
        allow(GitHub).to receive(:get_draft_release).and_return({
          "id"     => 456,
          "draft"  => true,
          "assets" => [{ "id" => 101, "name" => "foo.bottle.tar.gz" }],
        })
        allow(GitHub::API).to receive(:open_rest).and_raise("Draft asset must not be deleted")
      end

      it "keeps a draft asset" do
        bottles_hash = {
          "foo" => {
            "bottle" => {
              "root_url" => "https://github.com/homebrew/homebrew-core/releases/download/test",
              "tags"     => {
                "arm64" => {
                  "filename"       => "foo.bottle.tar.gz",
                  "local_filename" => (mktmpdir/"missing.bottle.tar.gz").to_s,
                },
              },
            },
          },
        }
        expect { described_class.new.upload_bottles(bottles_hash) }
          .to raise_error(GitHub::API::Error, /not a readable file/)
      end
    end
  end
end
