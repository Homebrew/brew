# typed: strict
# frozen_string_literal: true

require "cmd/desc"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::Desc do
  it_behaves_like "parseable arguments"

  it "shows a given Formula and Cask description", :cask, :integration_test do
    setup_test_formula "testball"

    expect { brew "desc", "testball", "local-transmission" }
      .to output("local-transmission: (Transmission) BitTorrent client\ntestball: Some test\n").to_stdout
      .and not_to_output.to_stderr
      .and be_a_success
  end

  context "with an installed cask that was deprecated and then disabled" do
    sig { returns(Cask::Cask) }
    subject(:cask) do
      Cask::Cask.new("local-transmission") do
        version "2.61"
        name "Transmission"
        desc "BitTorrent client"
        url "https://example.com/local-transmission.zip"
        deprecate! date: "2020-01-01", because: :unmaintained
        disable! date: "2021-01-01", because: :discontinued
      end
    end

    before do
      allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)

      allow(cmd.args.named).to receive(:to_formulae_and_casks).and_return([cask])
      allow(Cask::Caskroom).to receive(:casks).and_return([cask])
      allow(Cask::CaskLoader).to receive(:load).with("local-transmission").and_return(cask)
    end

    sig { returns(Homebrew::Cmd::Desc) }
    let(:cmd) { described_class.new(["--cask", "local-transmission"]) }

    it "shows an installed cask as disabled when it is also deprecated" do
      expect { cmd.run }
        .to output(/local-transmission .*✔.*\(disabled\).*: \(Transmission\) BitTorrent client/).to_stdout
        .and not_to_output.to_stderr
    end
  end

  context "when two taps provide the same cask token", :cask, :trust_store do
    include_context "with a cask installed from a third-party tap"

    before do
      allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)
      ENV["HOMEBREW_NO_EMOJI"] = "1"
    end

    it "keeps each cask's name, description and install status together" do
      expect do
        described_class.new(["--cask", fork_name]).run
        described_class.new(["--cask", "pharo", fork_name]).run
      end.to output(<<~EOS).to_stdout
        third-party/tap/pharo (installed): (Pharo) Cask from a third-party tap
        pharo: Core cask
        third-party/tap/pharo (installed): (Pharo) Cask from a third-party tap
      EOS
    end
  end

  context "without a description" do
    sig { returns(Cask::Cask) }
    let!(:cask) do
      Cask::Cask.new("no-description") do
        version "1.0"
        name "No Description"
        url "https://example.com/no-description.zip"
      end
    end

    it "omits a Cask" do
      cmd = described_class.new(["--cask", "no-description"])

      allow(cmd.args.named).to receive(:to_formulae_and_casks).and_return([cask])

      expect { cmd.run }.to not_to_output.to_stdout.and not_to_output.to_stderr
    end
  end

  it "successfully searches without API by default", :aggregate_failures do
    expect(Homebrew::Search).to receive(:search_descriptions)
      .with("testball", anything, search_type: Descriptions::SearchField::Either)

    with_env(
      "HOMEBREW_NO_INSTALL_FROM_API"  => "1",
      "HOMEBREW_REQUIRE_TAP_TRUST"    => nil,
      "HOMEBREW_NO_REQUIRE_TAP_TRUST" => nil,
    ) do
      expect { described_class.new(["--search", "testball"]).run }.to not_to_output.to_stderr
    end
  end

  it "successfully searches with API", :aggregate_failures do
    expect(Homebrew::Search).to receive(:search_descriptions)
      .with("testball", anything, search_type: Descriptions::SearchField::Either)

    expect { described_class.new(["--search", "testball"]).run }
      .to not_to_output.to_stderr
  end
end
