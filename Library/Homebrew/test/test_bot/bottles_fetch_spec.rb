# typed: strict
# frozen_string_literal: true

require "test_bot"
require "dev-cmd/test-bot"

RSpec.describe Homebrew::TestBot::BottlesFetch do
  describe "#run!" do
    context "with a merge that drops existing transition coverage" do
      sig { returns(Homebrew::TestBot::BottlesFetch) }
      let(:fetch) { described_class.new(tap: nil, git: nil, dry_run: true, fail_fast: false, verbose: false) }

      before do
        current = formula("transition-test") do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/transition-test-2.0.tar.gz"
          bottle { sha256 arm64_tahoe: ("a" * 64).to_s }
        end
        allow(Formula).to receive(:[]).with(current.name).and_return(current)
        allow_any_instance_of(BottleTransition).to receive(:required?).and_return(true)

        fetch.testing_formulae = [current.name]
      end

      it "rejects the merge" do
        expect { fetch.run!(args: instance_double(Homebrew::Cmd::TestBotCmd::Args)) }
          .to raise_error(UsageError, /before publishing or merging/)
      end
    end

    context "with Utils::Bottles::Tag objects from the bottle collector" do
      sig { returns(Homebrew::TestBot::BottlesFetch) }
      subject(:fetch) do
        # Regression test: bottle_specification.collector.tags returns Utils::Bottles::Tag objects,
        # not Symbols. The fetch_bottles! signature must accept Tag, not Symbol.
        described_class.new(tap: nil, git: nil, dry_run: true, fail_fast: false, verbose: false)
      end

      sig { returns(Utils::Bottles::Tag) }
      let(:tag) { Utils::Bottles::Tag.new(system: :sequoia, arch: :arm64) }

      before do
        fetch.testing_formulae = ["some-formula"]

        allow(fetch).to receive(:formulae_by_tag).and_return({ tag => Set["some-formula"] })
        allow(fetch).to receive(:cleanup_during!)
      end

      it "accepts the tags" do
        fetch.run!(args: instance_double(Homebrew::Cmd::TestBotCmd::Args))

        last_step = fetch.steps.fetch(-1)
        expect(last_step).to be_passed.and have_attributes(command: include("--bottle-tag=#{tag}"))
      end
    end

    context "with a formula bottled for several platforms" do
      sig { returns(Homebrew::TestBot::BottlesFetch) }
      subject(:fetch) { described_class.new(tap: nil, git: nil, dry_run: true, fail_fast: false, verbose: false) }

      sig { params(options: String).returns(T::Array[String]) }
      def fetch_commands(*options)
        fetch.run!(args: Homebrew::Cmd::TestBotCmd.new(options).args)
        fetch.steps.map { |step| step.command.join(" ") }
      end

      sig { void }
      def stub_low_disk_space
        allow(Utils).to receive(:safe_popen_read).and_call_original
        allow(Utils).to receive(:safe_popen_read).with(hash_including("BLOCKSIZE"), "df", HOMEBREW_CACHE.to_s)
                                                 .and_return("Filesystem Size Used Available\n/dev/disk1 500 495 5\n")
        allow(Utils).to receive(:safe_popen_read).with("brew", "list", "--full-name", "--formulae")
                                                 .and_return("foo\nbar\n")
      end

      before do
        ENV.delete("GITHUB_ACTIONS")
        bottled = formula("bottled") do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/bottled-1.0.tar.gz"
          bottle do
            sha256 arm64_sequoia: "a" * 64
            sha256 x86_64_linux: "b" * 64
          end
        end
        allow(Formula).to receive(:[]).with("bottled").and_return(bottled)
        fetch.testing_formulae = ["bottled"]
      end

      it "fetches the bottles for each platform" do
        expect(fetch_commands).to contain_exactly(
          "brew fetch --retry --formulae --bottle-tag=arm64_sequoia bottled",
          "brew fetch --retry --formulae --bottle-tag=x86_64_linux bottled",
        )
      end

      it "empties the cache before each fetch and uninstalls formulae before later ones when disk space is low" do
        stub_low_disk_space

        expect(fetch_commands("--cleanup")).to eq([
          "rm -rf #{HOMEBREW_CACHE}",
          "brew fetch --retry --formulae --bottle-tag=arm64_sequoia bottled",
          "rm -rf #{HOMEBREW_CACHE}",
          "brew uninstall --force --ignore-dependencies foo bar",
          "brew fetch --retry --formulae --bottle-tag=x86_64_linux bottled",
        ])
      end

      it "preserves logs stored inside the cache while emptying it" do
        stub_low_disk_space
        logs = HOMEBREW_CACHE/"Logs"
        logs.mkpath
        stub_const("HOMEBREW_LOGS", logs)
        ENV["TMPDIR"] = mktmpdir.to_s

        expect(fetch_commands("--cleanup").first(3)).to match([
          a_string_starting_with("mv #{logs} "),
          "rm -rf #{HOMEBREW_CACHE}",
          a_string_matching(%r{\Amv \S+/Logs #{logs}\z}),
        ])
      end
    end
  end
end
