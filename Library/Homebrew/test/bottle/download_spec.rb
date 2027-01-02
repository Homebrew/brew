# typed: strict
# frozen_string_literal: true

require "bottle"
require "bottle_specification"

RSpec.describe Bottle do
  describe "#fetch" do
    sig { returns(String) }
    def bottle_domain = "https://mirror.example.com/homebrew-bottles"

    sig { params(root_url: String).returns(Bottle) }
    def test_bottle(root_url)
      bottle_spec = BottleSpecification.new
      bottle_spec.root_url(root_url)
      bottle_spec.sha256(cellar: :any_skip_relocation, arm64_big_sur: "deadbeef" * 8)
      described_class.new(nil, bottle_spec, Utils::Bottles::Tag.from_symbol(:arm64_big_sur),
                          name: "foo", pkg_version: PkgVersion.new(Version.new("1.2.3"), 0))
    end

    sig { params(bottle: Bottle).returns(DownloadError) }
    def missing_bottle_error(bottle) = DownloadError.new(bottle, RuntimeError.new("bottle missing"))

    context "when a custom bottle domain does not have the bottle" do
      sig { returns(Bottle) }
      let(:bottle) { test_bottle(bottle_domain) }

      before do
        ENV["HOMEBREW_BOTTLE_DOMAIN"] = bottle_domain
        allow(bottle.resource).to receive(:fetch) do
          raise missing_bottle_error(bottle) unless bottle.url&.start_with?(HOMEBREW_BOTTLE_DEFAULT_DOMAIN)

          bottle.cached_download
        end
      end

      it "fetches the bottle and its tab from the default domain instead", :aggregate_failures do
        expect(Resource::BottleManifest).to receive(:new).and_wrap_original do |original, *args|
          original.call(*args).tap { |manifest| expect(manifest).to receive(:fetch) }
        end

        expect { bottle.fetch }
          .to output("Warning: Bottle missing, falling back to the default domain...\n").to_stderr
        expect(bottle.url).to start_with(HOMEBREW_BOTTLE_DEFAULT_DOMAIN)
      end
    end

    it "raises the download error when the default domain does not have the bottle" do
      ENV.delete("HOMEBREW_BOTTLE_DOMAIN")
      bottle = test_bottle(HOMEBREW_BOTTLE_DEFAULT_DOMAIN)
      allow(bottle.resource).to receive(:fetch).and_raise(missing_bottle_error(bottle))

      expect { bottle.fetch }.to raise_error(DownloadError, /bottle missing/)
    end
  end
end
