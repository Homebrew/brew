# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/generate-bottle-ci-matrix"

RSpec.describe Homebrew::DevCmd::GenerateBottleCiMatrix do
  it_behaves_like "parseable arguments"

  it "requires `GITHUB_RUN_ID`" do
    ENV.delete("GITHUB_RUN_ID")

    expect { described_class.new(["--runners=15", "testball"]).run }
      .to raise_error(UsageError, /The `\$GITHUB_RUN_ID` environment variable must be set\./)
  end

  context "with named runners" do
    sig { returns(T::Array[[Utils::Bottles::Tag, T::Boolean]]) }
    subject(:tag_checks) do
      command = described_class.new(["--runners=#{runners.keys.join(",")}", "testball"])
      bottle_specification = instance_double(BottleSpecification)
      formula = instance_double(Formula, name: "testball", bottle_specification:)
      tag_checks = []
      allow(command.args.named).to receive(:to_formulae).and_return([formula])
      allow(command).to receive(:puts)
      allow(bottle_specification).to receive(:tag?) do |tag, no_older_versions:|
        tag_checks << [tag, no_older_versions]
        false
      end
      ENV["GITHUB_RUN_ID"] = "123"
      ENV.delete("GITHUB_OUTPUT")

      command.run
      tag_checks
    end

    sig { returns(T::Hash[String, Utils::Bottles::Tag]) }
    let(:runners) do
      {
        "15"                  => Utils::Bottles::Tag.from_symbol(:x86_64_sequoia),
        "15.4-arm64"          => Utils::Bottles::Tag.from_symbol(:arm64_sequoia),
        "ubuntu-latest"       => Utils::Bottles.tag(:x86_64_linux),
        "ubuntu-24.04-arm"    => Utils::Bottles.tag(:arm64_linux),
        "linux-arm64"         => Utils::Bottles.tag(:arm64_linux),
        "linux-x86_64"        => Utils::Bottles.tag(:x86_64_linux),
        "linux-self-hosted-1" => Utils::Bottles.tag(:x86_64_linux),
      }
    end

    it "checks runners against their bottle tags" do
      expect(tag_checks).to eq(runners.values.map { |tag| [tag, true] })
    end
  end

  context "with an existing Linux ARM bottle" do
    sig { returns(Homebrew::DevCmd::GenerateBottleCiMatrix) }
    let!(:command) { described_class.new(["--runners=linux-arm64", "testball"]) }

    before do
      bottle_specification = instance_double(BottleSpecification, tag?: true)
      formula = instance_double(Formula, name: "testball", bottle_specification:)
      allow(command.args.named).to receive(:to_formulae).and_return([formula])
      ENV["GITHUB_RUN_ID"] = "123"
      ENV.delete("GITHUB_OUTPUT")
    end

    it "fails the check" do
      expect { command.run }
        .to change(Homebrew, :failed?).from(false)
                                      .to(true)
                                      .and output(/testball already has a bottle for arm64_linux/).to_stderr
    end
  end

  context "with dispatched runners" do
    sig { returns(Pathname) }
    subject(:github_output) { mktmpdir/"github-output" }

    before { setup_test_formula "testball" }

    sig { returns(T::Hash[String, String]) }
    let(:env) { { "GITHUB_OUTPUT" => github_output.to_s, "GITHUB_RUN_ID" => "123" } }

    it "generates the dispatched bottle runner matrix", :aggregate_failures, :integration_test do
      runners = "15-arm64,ubuntu-24.04-arm,linux-arm64,linux-x86_64,custom-runner"
      expect { brew "generate-bottle-ci-matrix", "--runners=#{runners}", "testball", env }
        .to be_a_success.and output(/"runner": "linux-arm64-123-dispatch"/).to_stdout
      expect(JSON.parse(github_output.read.delete_prefix("runners="))).to eq([
        { "runner" => "15-arm64-123-dispatch", "cleanup" => false },
        {
          "runner"    => "ubuntu-24.04-arm",
          "container" => {
            "image"   => "ghcr.io/homebrew/brew:main",
            "options" => "--user=linuxbrew",
          },
          "workdir"   => "/github/home",
          "cleanup"   => false,
        },
        { "runner" => "linux-arm64-123-dispatch", "cleanup" => false },
        { "runner" => "linux-x86_64-123-dispatch", "cleanup" => false },
        { "runner" => "custom-runner", "cleanup" => true },
      ])
    end
  end
end
