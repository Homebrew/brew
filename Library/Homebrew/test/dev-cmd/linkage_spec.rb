# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/linkage"

RSpec.describe Homebrew::DevCmd::Linkage do
  it_behaves_like "parseable arguments"

  it "checks installed Formulae", :aggregate_failures, :integration_test do
    setup_test_formula "testball", tab_attributes: { installed_on_request: true }

    expect { brew "linkage" }
      .to be_a_success
      .and not_to_output.to_stdout
      .and not_to_output.to_stderr
    expect { brew "linkage", "testball" }
      .to be_a_success
      .and not_to_output.to_stdout
      .and not_to_output.to_stderr
  end

  context "with a file that links to an @rpath library", :needs_macos do
    sig { returns(Pathname) }
    let(:file) { HOMEBREW_CELLAR/"testball/0.1/bin/tool" }

    before do
      require "macho"

      file.dirname.mkpath
      FileUtils.cp TEST_FIXTURE_DIR/"mach/x86_64.dylib", file
      MachO::Tools.change_install_name(file.to_s, "/usr/lib/libSystem.B.dylib", "@rpath/libmissing.dylib")
    end

    sig { void }
    def run_linkage = described_class.new(%w[--test --strict testball]).run

    it "does not report an existing rpath as missing when using the cache" do
      MachO::Tools.add_rpath(file.to_s, "/usr/lib/swift")
      run_linkage

      expect { run_linkage }.not_to output.to_stdout
    end

    it "reports a missing rpath with and without the cache" do
      expect { 2.times { run_linkage } }.to output("Files with missing rpath:\n  #{file}\n" * 2).to_stdout
    end

    it "ignores a cached file that has been removed" do
      MachO::Tools.add_rpath(file.to_s, "/usr/lib/swift")
      run_linkage
      file.unlink

      expect { run_linkage }.not_to output.to_stdout
    end
  end

  describe "#run" do
    sig { returns(RSpec::Mocks::InstanceVerifyingDouble) }
    let(:checker) do
      instance_double(LinkageChecker, display_test_output: nil, display_reverse_output: nil,
                                      broken_library_linkage?: false)
    end

    before do
      keg = instance_double(Keg, name: "testball")
      allow(Formula).to receive(:installed).and_return([instance_double(Formula, any_installed_keg: keg)])
      allow(LinkageChecker).to receive(:new).with(keg, cache_db: anything).and_return(checker)
    end

    it "fails `--test --strict` when an installed keg has broken linkage", :aggregate_failures do
      allow(checker).to receive(:broken_library_linkage?).with(test: true, strict: true).and_return(true)
      expect(checker).to receive(:display_test_output).with(strict: true)

      described_class.new(["--test", "--strict"]).run

      expect(Homebrew).to have_failed
    end

    it "passes `--test` when the linkage of every installed keg is intact", :aggregate_failures do
      expect(checker).to receive(:display_test_output).with(strict: false)

      described_class.new(["--test"]).run

      expect(Homebrew).not_to have_failed
    end

    it "displays the reverse linkage with `--reverse`" do
      expect(checker).to receive(:display_reverse_output)

      described_class.new(["--reverse"]).run
    end
  end

  it "accepts no_linkage dependency tag" do
    expect(formula("testball") do
      T.bind(self, T.class_of(Formula))
      url "file://#{TEST_FIXTURE_DIR}/tarballs/testball-0.1.tbz"
      sha256 TESTBALL_SHA256

      depends_on "foo" => :no_linkage
    end.deps.first).to be_no_linkage
  end
end
