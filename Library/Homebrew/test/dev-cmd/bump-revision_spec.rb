# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/bump-revision"

RSpec.describe Homebrew::DevCmd::BumpRevision do
  it_behaves_like "parseable arguments"

  it "previews a Formula revision bump", :integration_test do
    setup_test_formula "testball"

    expect { brew "bump-revision", "--dry-run", "testball" }
      .to output(/add "revision 1"/).to_stdout
      .and not_to_output.to_stderr
      .and be_a_success
  end

  describe "#run" do
    sig { returns(Pathname) }
    def formula_path = CoreTap.instance.new_formula_path("testball")

    before { allow(Utils::GemSetup).to receive(:install_bundler_gems!) }

    sig { params(stanzas: String, flags: String).void }
    def bump_revision(stanzas, *flags)
      write_test_file(formula_path, <<~RUBY)
        class Testball < Formula
          url "https://brew.sh/testball-0.1.tar.gz"
          #{stanzas}
        end
      RUBY
      CoreTap.instance.clear_cache
      described_class.new([*flags, "testball"]).run
    end

    it "previews the replacement of an existing revision" do
      expect { bump_revision("revision 1", "--dry-run") }
        .to output(/replace "revision 1" with "revision 2"/).to_stdout
    end

    it "adds a revision to a formula without one" do
      bump_revision("", "--write-only")

      expect(formula_path.read).to include("  revision 1\n")
    end

    it "increments an existing revision" do
      bump_revision("revision 1", "--write-only")

      expect(formula_path.read).to include("  revision 2\n")
    end

    it "removes the bottle block with `--remove-bottle-block`" do
      bump_revision(%Q(bottle do\n    sha256 arm64_tahoe: "#{"a" * 64}"\n  end), "--write-only",
                    "--remove-bottle-block")

      expect(formula_path.read).not_to include("bottle do")
    end
  end
end
