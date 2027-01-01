# typed: true
# frozen_string_literal: true

require "bottle_specification"

RSpec.describe BottleSpecification do
  sig { returns(BottleSpecification) }
  subject(:bottle_spec) { described_class.new }

  describe "#sha256" do
    it "works without cellar" do
      checksums = {
        arm64_tahoe: "deadbeef" * 8,
        tahoe:       "faceb00c" * 8,
        sequoia:     "baadf00d" * 8,
        sonoma:      "8badf00d" * 8,
      }

      checksums.each_pair do |cat, digest|
        bottle_spec.sha256(cat => digest)
        tag_spec = bottle_spec.tag_specification_for(Utils::Bottles::Tag.from_symbol(cat))
        expect(Checksum.new(digest)).to eq(tag_spec&.checksum)
      end
    end

    it "works with cellar", :aggregate_failures do
      checksums = [
        { cellar: :any_skip_relocation, tag: :arm64_tahoe, digest: "deadbeef" * 8 },
        { cellar: :any, tag: :tahoe, digest: "faceb00c" * 8 },
        { cellar: "/usr/local/Cellar", tag: :sequoia, digest: "baadf00d" * 8 },
        { cellar: Homebrew::DEFAULT_CELLAR, tag: :sonoma, digest: "8badf00d" * 8 },
      ]

      checksums.each do |checksum|
        bottle_spec.sha256(cellar: checksum[:cellar], checksum[:tag] => checksum[:digest])
        tag_spec = bottle_spec.tag_specification_for(Utils::Bottles::Tag.from_symbol(checksum[:tag]))
        expect(Checksum.new(checksum[:digest])).to eq(tag_spec&.checksum)
        expect(checksum[:tag]).to eq(tag_spec&.tag&.to_sym)
        checksum[:cellar] ||= Homebrew::DEFAULT_CELLAR
        expect(checksum[:cellar]).to eq(tag_spec&.cellar)
      end
    end

    it "stores a bottle's own manifest checksum beside its checksum" do
      bottle_spec.sha256(manifest_sha256: "deadbeef" * 8, arm64_tahoe: "faceb00c" * 8)
      tag_spec = bottle_spec.tag_specification_for(Utils::Bottles::Tag.from_symbol(:arm64_tahoe))

      expect([tag_spec&.checksum, tag_spec&.manifest_checksum])
        .to eq([Checksum.new("faceb00c" * 8), Checksum.new("deadbeef" * 8)])
    end

    it "rejects a bottle's own manifest checksum that is not a SHA-256" do
      expect { bottle_spec.sha256(manifest_sha256: "#{"deadbeef" * 8}\n", arm64_tahoe: "faceb00c" * 8) }
        .to raise_error(SystemExit)
    end

    it "requires a platform tag for :any_shorter" do
      expect { bottle_spec.sha256(cellar: :any_shorter, all: "deadbeef" * 8) }.to raise_error(SystemExit)
    end

    it "rejects legacy syntax" do
      expect { bottle_spec.sha256(("deadbeef" * 8) => :big_sur) }.to raise_error(LegacyDSLError)
    end
  end

  describe "#manifest_sha256" do
    it "is unset by default" do
      expect(bottle_spec.manifest_sha256).to be_nil
    end

    it "stores a digest in lower case" do
      bottle_spec.manifest_sha256("DEADBEEF" * 8)

      expect(bottle_spec.manifest_sha256).to eq("deadbeef" * 8)
    end

    it "rejects a value that is not a SHA-256" do
      expect { bottle_spec.manifest_sha256("deadbeef") }.to raise_error(SystemExit)
    end

    it "rejects a digest followed by a newline" do
      expect { bottle_spec.manifest_sha256("#{"deadbeef" * 8}\n") }.to raise_error(SystemExit)
    end

    it "rejects a digest on one line of several" do
      expect { bottle_spec.manifest_sha256("foo\n#{"deadbeef" * 8}\nbar") }.to raise_error(SystemExit)
    end
  end

  describe ".compatible_locations?" do
    it "checks if default bottles can be relocated" do
      expect(described_class.compatible_locations?).to be false
    end
  end

  describe "#compatible_locations?" do
    context "with a verified shorter-prefix bottle" do
      let(:tag) { Utils::Bottles::Tag.from_symbol(:x86_64_linux) }

      before do
        stub_const("Homebrew::DEFAULT_LINUX_CELLAR", "/home/linuxbrew/.linuxbrew/Cellar")
        bottle_spec.sha256(cellar: :any_shorter, x86_64_linux: "deadbeef" * 8)
        stub_const("HOMEBREW_PREFIX", Pathname("/short"))
        stub_const("HOMEBREW_CELLAR", HOMEBREW_PREFIX/"Cellar")
      end

      it "accepts a shorter prefix" do
        expect(bottle_spec.compatible_locations?(tag:)).to be true
      end

      it "still requires the build prefix when patching is disabled" do
        expect { ENV["HOMEBREW_NO_RELOCATE_BUILD_PREFIX"] = "1" }
          .to change { bottle_spec.compatible_locations?(tag:) }.from(true).to(false)
      end

      it "only accepts a longer prefix when the bottle was built with enough padding" do
        stub_const("HOMEBREW_PREFIX", Pathname("/#{"p" * 26}"))
        stub_const("HOMEBREW_CELLAR", HOMEBREW_PREFIX/"Cellar")

        expect([bottle_spec.compatible_locations?(tag:),
                bottle_spec.compatible_locations?(tag:, built_prefix: tag.padded_prefix, padded_prefix: true)])
          .to eq([false, true])
      end
    end

    it "accepts a longer bottle cellar by default" do
      bottle_spec.sha256(cellar: "#{HOMEBREW_CELLAR}-longer", Utils::Bottles.tag.to_sym => "deadbeef" * 8)

      expect(bottle_spec.compatible_locations?).to be true
    end

    it "rejects a longer bottle cellar when build prefix relocation is disabled" do
      ENV["HOMEBREW_NO_RELOCATE_BUILD_PREFIX"] = "1"
      bottle_spec.sha256(cellar: "#{HOMEBREW_CELLAR}-longer", Utils::Bottles.tag.to_sym => "deadbeef" * 8)

      expect(bottle_spec.compatible_locations?).to be false
    end

    it "accepts a padded bottle from tab metadata" do
      tag = Utils::Bottles::Tag.from_symbol(:arm64_tahoe)
      bottle_spec.sha256(tag.to_sym => "deadbeef" * 8)
      stub_const("HOMEBREW_PREFIX", Pathname("/short"))
      stub_const("HOMEBREW_CELLAR", HOMEBREW_PREFIX/"Cellar")

      expect(bottle_spec.compatible_locations?(tag:, built_prefix: tag.padded_prefix, padded_prefix: true)).to be true
    end

    it "rejects a padded bottle when the local prefix is longer than 64 bytes" do
      tag = Utils::Bottles::Tag.from_symbol(:arm64_tahoe)
      bottle_spec.sha256(tag.to_sym => "deadbeef" * 8)
      stub_const("HOMEBREW_PREFIX", Pathname("/#{"p" * 64}"))
      stub_const("HOMEBREW_CELLAR", HOMEBREW_PREFIX/"Cellar")

      expect(bottle_spec.compatible_locations?(tag:, built_prefix: tag.padded_prefix,
                                               padded_prefix: true)).to be false
    end
  end

  describe "#tag_to_cellar" do
    it "returns the cellar for a tag" do
      expect(bottle_spec.tag_to_cellar).to eq Utils::Bottles.tag.default_cellar
    end
  end

  describe "#skip_relocation?" do
    let(:tag) { Utils::Bottles.tag.to_sym }
    let(:digest) { "deadbeef" * 8 }

    it "returns false when there is no matching spec" do
      expect(bottle_spec.skip_relocation?).to be false
    end

    context "with a bottle built on Homebrew 5.1.15" do
      let(:tab) { Tab.new(homebrew_version: "5.1.15") }

      it "returns true for `:any_skip_relocation` cellar" do
        bottle_spec.sha256(cellar: :any_skip_relocation, tag => digest)
        expect(bottle_spec.skip_relocation?(tab:)).to be true
      end

      it "returns false for `:any` cellar" do
        bottle_spec.sha256(cellar: :any, tag => digest)
        expect(bottle_spec.skip_relocation?(tab:)).to be false
      end
    end

    context "with a bottle built on Homebrew 5.1.14" do
      let(:tab) { Tab.new(homebrew_version: "5.1.14") }

      it "returns false for `:any_skip_relocation` cellar on Linux", :needs_linux do
        bottle_spec.sha256(cellar: :any_skip_relocation, tag => digest)
        expect(bottle_spec.skip_relocation?(tab:)).to be false
      end

      it "returns false for `:any` cellar" do
        bottle_spec.sha256(cellar: :any, tag => digest)
        expect(bottle_spec.skip_relocation?(tab:)).to be false
      end
    end

    context "without a tab" do
      it "returns false for `:any_skip_relocation` cellar on Linux", :needs_linux do
        bottle_spec.sha256(cellar: :any_skip_relocation, tag => digest)
        expect(bottle_spec.skip_relocation?).to be false
      end

      it "returns true for `:any_skip_relocation` cellar on macOS", :needs_macos do
        bottle_spec.sha256(cellar: :any_skip_relocation, tag => digest)
        expect(bottle_spec.skip_relocation?).to be true
      end

      it "returns false for `:any` cellar" do
        bottle_spec.sha256(cellar: :any, tag => digest)
        expect(bottle_spec.skip_relocation?).to be false
      end
    end
  end

  specify "#rebuild" do
    bottle_spec.rebuild(1337)
    expect(bottle_spec.rebuild).to eq(1337)
  end

  specify "#root_url" do
    bottle_spec.root_url("https://example.com")
    expect(bottle_spec.root_url).to eq("https://example.com")
  end

  it "defaults the root URL to a bottle domain that is not GitHub Packages" do
    ENV["HOMEBREW_BOTTLE_DOMAIN"] = "https://bottles.example.com"

    expect(bottle_spec.root_url).to eq("https://bottles.example.com")
  end

  it "is not equal to anything that is not a bottle specification" do
    expect(bottle_spec).not_to eq(bottle_spec.root_url)
  end
end
