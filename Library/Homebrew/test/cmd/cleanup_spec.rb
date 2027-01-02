# typed: strict
# frozen_string_literal: true

require "cmd/cleanup"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::CleanupCmd do
  before do
    FileUtils.mkdir_p HOMEBREW_LIBRARY/"Homebrew/vendor/"
    FileUtils.touch HOMEBREW_LIBRARY/"Homebrew/vendor/portable-ruby-version"
  end

  after do
    FileUtils.rm_rf HOMEBREW_LIBRARY/"Homebrew"
  end

  it_behaves_like "parseable arguments"

  describe "--prune=all", :cask, :integration_test do
    it "removes all files in Homebrew's cache", :aggregate_failures do
      setup_test_formula "testball"
      (HOMEBREW_CACHE/"test").write "test"

      expect { brew "cleanup", "--prune=all" }
        .to output(include("#{HOMEBREW_CACHE}/test")).to_stdout.and not_to_output.to_stderr.and be_a_success
      expect { brew "cleanup", "--dry-run", "testball", cask_path("local-caffeine") }.to be_a_success
    end
  end

  describe "#run" do
    sig {
      params(disk_cleanup_size: Integer, unremovable_kegs: T::Array[Keg])
        .returns(RSpec::Mocks::InstanceVerifyingDouble)
    }
    def stub_cleanup(disk_cleanup_size: 0, unremovable_kegs: [])
      cleanup = instance_double(Homebrew::Cleanup, clean!: nil, disk_cleanup_size:, unremovable_kegs:)
      allow(Homebrew::Cleanup).to receive(:new).and_return(cleanup)
      cleanup
    end

    it "removes cache files older than the number of days given to --prune" do
      expect(Homebrew::Cleanup).to receive(:new).with(dry_run: false, scrub: false, days: 3).and_return(stub_cleanup)

      described_class.new(["--prune=3"]).run
    end

    it "rejects a --prune value that is neither a number nor all" do
      expect { described_class.new(["--prune=soon"]).run }
        .to raise_error(UsageError, /`--prune` expects an integer or `all`\./)
    end

    it "only prunes the prefix with --prune-prefix", :aggregate_failures do
      lib = HOMEBREW_PREFIX/"lib"
      lib.mkpath
      FileUtils.ln_s lib/"missing", lib/"broken"
      cached_download = HOMEBREW_CACHE/"download"
      FileUtils.touch cached_download

      described_class.new(["--prune=all", "--prune-prefix"]).run

      expect(lib/"broken").not_to be_a_symlink
      expect(cached_download).to exist
    end

    it "estimates the disk space that --dry-run would free" do
      stub_cleanup(disk_cleanup_size: 2000)

      expect { described_class.new(["--dry-run"]).run }
        .to output("==> This operation would free approximately 2KB of disk space.\n").to_stdout
    end

    it "fails when old kegs could not be removed", :aggregate_failures do
      keg = Keg.new((HOMEBREW_CELLAR/"testball/1.0").tap(&:mkpath))
      stub_cleanup(unremovable_kegs: [keg])

      expect { described_class.new([]).run }.to output(<<~EOS).to_stderr
        Error: Could not remove these old kegs. Make sure you can write to:
          #{keg}
      EOS
      expect(Homebrew).to have_failed
    end
  end
end
