# typed: true
# frozen_string_literal: true

require "patch"

RSpec.describe Patch do
  describe "#create" do
    context "with a simple patch" do
      subject(:patch) { described_class.create(:p2, nil) }

      specify(:aggregate_failures) do
        expect(patch).to be_a ExternalPatch
        expect(patch).to be_external
      end

      it(:strip) { expect(patch.strip).to eq(:p2) }
    end

    context "with a string patch" do
      subject(:patch) { described_class.create(:p0, "foo") }

      it { is_expected.to be_a StringPatch }
      it(:strip) { expect(patch.strip).to eq(:p0) }
    end

    context "with a string patch without strip" do
      subject(:patch) { described_class.create("foo", nil) }

      it { is_expected.to be_a StringPatch }
      it(:strip) { expect(patch.strip).to eq(:p1) }
    end

    context "with a data patch" do
      subject(:patch) { described_class.create(:p0, :DATA) }

      it { is_expected.to be_a DATAPatch }
      it(:strip) { expect(patch.strip).to eq(:p0) }
    end

    context "with a data patch without strip" do
      subject(:patch) { described_class.create(:DATA, nil) }

      it { is_expected.to be_a DATAPatch }
      it(:strip) { expect(patch.strip).to eq(:p1) }
    end

    context "with a local file patch" do
      subject(:patch) { described_class.create(:p0, nil) { file "Patches/foo.diff" } }

      specify(:aggregate_failures) do
        expect(patch).to be_a LocalPatch
        expect(patch).not_to be_external
      end

      it(:strip) { expect(patch.strip).to eq(:p0) }
      it(:inspect) { expect(patch.inspect).to eq('#<LocalPatch: :p0 "Patches/foo.diff">') }
    end

    it "rejects blank local file patch paths" do
      expect do
        described_class.create(:p1, nil) { file "" }
      end.to raise_error(ArgumentError, "Patch file must be a relative path within the repository.")
    end

    it "rejects current directory local file patch paths" do
      expect do
        described_class.create(:p1, nil) { file "." }
      end.to raise_error(ArgumentError, "Patch file must be a relative path within the repository.")
    end

    it "rejects parent directory local file patch paths" do
      expect do
        described_class.create(:p1, nil) { file ".." }
      end.to raise_error(ArgumentError, "Patch file must be a relative path within the repository.")
    end

    it "rejects local file patch paths ending in a slash" do
      expect do
        described_class.create(:p1, nil) { file "Patches/" }
      end.to raise_error(ArgumentError, "Patch file must be a relative path within the repository.")
    end

    it "rejects local file patches outside the repository" do
      expect do
        described_class.create(:p1, nil) { file "../foo.diff" }
      end.to raise_error(ArgumentError, "Patch file must be a relative path within the repository.")
    end

    it "rejects absolute local file patches" do
      expect do
        described_class.create(:p1, nil) { file "/tmp/foo.diff" }
      end.to raise_error(ArgumentError, "Patch file must be a relative path within the repository.")
    end

    context "with URLs" do
      let(:invalid_patch) do
        described_class.create(:p1, nil) do
          file "Patches/foo.diff"
          url "https://brew.sh/foo.diff"
        end
      end

      it "rejects local file patches" do
        expect { invalid_patch }.to raise_error(ArgumentError, "Patch cannot have both `file` and `url`.")
      end
    end

    context "with sha256" do
      let(:invalid_patch) do
        described_class.create(:p1, nil) do
          file "Patches/foo.diff"
          sha256 "63376b8fdd6613a91976106d9376069274191860cd58f039b29ff16de1925621"
        end
      end

      it "rejects local file patches" do
        expect { invalid_patch }.to raise_error(ArgumentError, "Patch cannot use `sha256` with `file`.")
      end
    end

    it "accepts local file patches with directory" do
      patch = described_class.create(:p1, nil) do
        file "Patches/foo.diff"
        directory "subdir"
      end

      expect(patch).to be_a(LocalPatch).and have_attributes(directory: "subdir")
    end

    context "with apply" do
      let(:invalid_patch) do
        described_class.create(:p1, nil) do
          file "Patches/foo.diff"
          apply "foo.diff"
        end
      end

      it "rejects local file patches" do
        expect { invalid_patch }.to raise_error(ArgumentError, "Patch cannot use `apply` with `file`.")
      end
    end
  end

  describe ".extract_cves" do
    context "with strings containing CVE identifiers" do
      let(:result) do
        described_class.extract_cves(
          "patches/any/CVE-2024-2961.patch",
          "patches/28-cve-2022-0529-and-cve-2022-0530.patch",
          "patches/any/CVE-2024-33601_33602.patch",
          "https://example.com/fix.diff",
        )
      end

      it "extracts and normalises the identifiers" do
        expect(result).to eq(%w[CVE-2024-2961 CVE-2022-0529 CVE-2022-0530 CVE-2024-33601])
      end
    end

    it "returns an empty array when nothing matches" do
      expect(described_class.extract_cves("foo", "bar.patch")).to eq([])
    end
  end

  describe ".resolves_type" do
    test_each([
      ["CVE-2024-1234", "security"],
      ["GHSA-xr7r-f8xq-vfvv", "security"],
      ["OSV-2023-298", "security"],
      ["https://github.com/foo/bar/issues/1", "defect"],
    ]) do |input, expected|
      it "classifies CVE, GHSA and OSV identifiers as security and everything else as defect for #{input.inspect}" do
        expect(described_class.resolves_type(input)).to eq(expected)
      end
    end
  end

  describe ".ensure_targets_within!" do
    it "allows targets that stay within the source tree" do
      mktmpdir do |base|
        (base/"src").mkpath
        (base/"src/foo.c").write("old\n")
        patch = <<~EOS
          --- a/src/foo.c
          +++ b/src/foo.c
          @@ -1 +1 @@
          -old
          +new
        EOS

        expect { described_class.ensure_targets_within!(patch, strip: :p1, base:) }.not_to raise_error
      end
    end

    it "allows /dev/null headers for added or deleted files" do
      mktmpdir do |base|
        patch = <<~EOS
          --- /dev/null
          +++ b/new.c
          @@ -0,0 +1 @@
          +new
        EOS

        expect { described_class.ensure_targets_within!(patch, strip: :p1, base:) }.not_to raise_error
      end
    end

    it "allows a context diff whose selected target stays within the source tree" do
      mktmpdir do |base|
        (base/"lib/sh").mkpath
        (base/"lib/sh/foo.c").write("old\n")
        patch = <<~EOS
          *** ../pkg-1.0-patched/lib/sh/foo.c	2024-01-01
          --- lib/sh/foo.c	2024-01-01
          ***************
          *** 1 ****
          ! old
          --- 1 ----
          ! new
        EOS

        expect { described_class.ensure_targets_within!(patch, strip: :p0, base:) }.not_to raise_error
      end
    end

    it "rejects an Index header that escapes via `..`", :needs_macos do
      skip "Requires BSD `patch`." if MacOS.version < :ventura

      base = mktmpdir
      patch = <<~EOS
        Index: a/../escape.txt
        ===================================================================
        @@ -0,0 +1 @@
        +owned
      EOS

      expect { described_class.ensure_targets_within!(patch, strip: :p1, base:) }
        .to raise_error(/escapes the staged source tree/)
    end

    context "with an ed-format diff" do
      let(:base) { mktmpdir }

      it "rejects the diff because `patch` does not report its targets" do
        (base/"src").mkpath
        (base/"src/foo.c").write("old\n")
        patch = <<~EOS
          Index: a/src/foo.c
          1c
          owned
          .
        EOS

        expect { described_class.ensure_targets_within!(patch, strip: :p1, base:) }
          .to raise_error(/no target paths to verify/)
      end
    end

    it "allows a normal-format diff, whose hunk headers resemble ed commands" do
      mktmpdir do |base|
        (base/"foo.c").write("old\n")
        patch = <<~EOS
          Index: foo.c
          1c1
          < old
          ---
          > new
        EOS

        expect { described_class.ensure_targets_within!(patch, strip: :p0, base:) }.not_to raise_error
      end
    end

    it "accepts empty patch text, which `patch` writes nothing for" do
      mktmpdir do |base|
        expect { described_class.ensure_targets_within!("", strip: :p1, base:) }.not_to raise_error
      end
    end

    it "rejects a patch that `patch` reports no targets for" do
      mktmpdir do |base|
        allow(Sandbox).to receive(:capture).and_return(instance_double(SystemCommand::Result, merged_output: ""))

        expect { described_class.ensure_targets_within!("--- a/src/foo.c\n", strip: :p1, base:) }
          .to raise_error(/no target paths to verify/)
      end
    end

    it "accepts a target whose name `patch` would otherwise quote" do
      mktmpdir do |base|
        (base/"li'nk").mkpath
        (base/"li'nk/v.c").write("old\n")
        patch = <<~EOS
          --- a/li'nk/v.c
          +++ b/li'nk/v.c
          @@ -1 +1 @@
          -old
          +new
        EOS

        expect { described_class.ensure_targets_within!(patch, strip: :p1, base:) }.not_to raise_error
      end
    end

    it "rejects an escaping symbolic link, which GNU patch names differently" do
      base = mktmpdir
      allow(Sandbox).to receive(:capture)
        .and_return(instance_double(SystemCommand::Result, merged_output: "checking symbolic link ../escape.txt\n"))

      expect { described_class.ensure_targets_within!("--- a/link\n", strip: :p1, base:) }
        .to raise_error(/escapes the staged source tree/)
    end

    context "with a GNU patch copy diagnostic" do
      let!(:base) { mktmpdir }

      before do
        allow(Sandbox).to receive(:capture).and_return(
          instance_double(SystemCommand::Result,
                          merged_output: "checking file src/bar.c (copied from ../escape.txt)\n"),
        )
      end

      it "rejects a source outside the tree" do
        expect { described_class.ensure_targets_within!("--- a/src/bar.c\n", strip: :p1, base:) }
          .to raise_error(/escapes the staged source tree/)
      end
    end

    it "rejects an escaping target that `patch` only names as a reject file", :needs_macos do
      skip "Requires BSD `patch`." if MacOS.version < :ventura

      base = mktmpdir
      patch = <<~EOS
        --- a/../escape.txt
        +++ b/../escape.txt
        @@ -1 +1 @@
        -old
        +owned
      EOS

      expect { described_class.ensure_targets_within!(patch, strip: :p1, base:) }
        .to raise_error(/escapes the staged source tree/)
    end

    context "with a symlinked directory" do
      let(:base) { mktmpdir }

      let(:patch) do
        <<~EOS
          --- a/src/lnk/../victim.txt
          +++ b/src/lnk/../victim.txt
          @@ -1 +1 @@
          -old
          +owned
        EOS
      end

      before do
        skip "Requires BSD `patch`." if MacOS.version < :ventura
        (base/"src").mkpath
        outside = base.parent/"outside"
        outside.mkpath
        (outside/"victim.txt").write("old\n")
        FileUtils.ln_s(outside.to_s, (base/"src/lnk").to_s)
      end

      it "rejects a target reaching outside through a symlinked directory", :needs_macos do
        expect { described_class.ensure_targets_within!(patch, strip: :p1, base:) }
          .to raise_error(/escapes the staged source tree/)
      end
    end
  end

  describe ".apply" do
    include Context

    let(:patch) do
      <<~EOS
        --- a/foo.c
        +++ b/foo.c
        @@ -1 +1 @@
        -old
        +new
      EOS
    end

    it "hides the `patch` output" do
      mktmpdir do |base|
        (base/"foo.c").write("old\n")

        expect { described_class.apply(patch, strip: :p1, base:) }.not_to output.to_stdout
      end
    end

    it "prints the `patch` output when verbose" do
      mktmpdir do |base|
        (base/"foo.c").write("old\n")

        expect { with_context(verbose: true) { described_class.apply(patch, strip: :p1, base:) } }
          .to output("patching file foo.c\n").to_stdout
      end
    end

    it "includes the `patch` output in the error when it fails" do
      mktmpdir do |base|
        (base/"foo.c").write("other\n")

        expect { described_class.apply(patch, strip: :p1, base:) }
          .to raise_error(ErrorDuringExecution, /patching file foo\.c/)
      end
    end
  end

  describe "#resolves" do
    context "with CVEs inferred from url and apply paths" do
      let(:typed_patch) do
        patch = described_class.create(:p1, nil) do
          url "https://example.com/CVE-2024-1111.patch"
          apply "patches/cve-2024-2222.patch"
          resolves "CVE-2024-3333"
        end
        T.cast(patch, ExternalPatch)
      end

      it "merges explicit resolves" do
        expect(typed_patch.resolves).to eq(["CVE-2024-3333", "CVE-2024-1111", "CVE-2024-2222"])
      end
    end

    context "with a local file patch" do
      let(:typed_patch) do
        patch = described_class.create(:p1, nil) do
          file "Patches/CVE-2024-1234.diff"
          resolves "CVE-2024-5678"
        end
        T.cast(patch, LocalPatch)
      end

      it "preserves explicit resolves and infers CVEs from the file path" do
        expect(typed_patch.resolves).to eq(["CVE-2024-5678", "CVE-2024-1234"])
      end
    end
  end

  describe "#type" do
    context "with an external patch" do
      let(:typed_patch) do
        patch = described_class.create(:p1, nil) do
          url "https://example.com/foo.diff"
          type :backport
        end
        T.cast(patch, ExternalPatch)
      end

      it "stores a valid type" do
        expect(typed_patch.type).to eq(:backport)
      end
    end

    context "with a local file patch" do
      let(:typed_patch) do
        patch = described_class.create(:p1, nil) do
          file "Patches/foo.diff"
          type :unofficial
        end
        T.cast(patch, LocalPatch)
      end

      it "preserves the type" do
        expect(typed_patch.type).to eq(:unofficial)
      end
    end

    context "with an invalid patch type" do
      let(:invalid_patch) do
        described_class.create(:p1, nil) do
          url "https://example.com/foo.diff"
          type :hotfix
        end
      end

      it "rejects the type" do
        expect { invalid_patch }.to raise_error(ArgumentError, /Patch type must be one of/)
      end
    end
  end

  describe "#patch_files" do
    subject(:patch) { described_class.create(:p2, nil) }

    context "when the patch is empty" do
      it(:resource) { expect(patch.resource).to be_a Resource::Patch }

      specify(:aggregate_failures) do
        expect(patch.patch_files).to eq(patch.resource.patch_files)
        expect(patch.patch_files).to eq([])
      end
    end

    it "accumulates individual patch files", :aggregate_failures do
      patch.resource.apply("patch1.diff")
      expect(patch.patch_files).to eq(["patch1.diff"])

      patch.resource.apply("patch2.diff", "patch3.diff")
      expect(patch.patch_files).to eq(["patch1.diff", "patch2.diff", "patch3.diff"])
    end

    it "deduplicates files across array and positional arguments", :aggregate_failures do
      patch.resource.apply("patch1.diff", "patch2.diff", "patch3.diff")
      patch.resource.apply(["patch4.diff", "patch5.diff"])
      expect(patch.patch_files.count).to eq(5)
      patch.resource.apply("patch4.diff", ["patch5.diff", "patch6.diff"], "patch7.diff")
      expect(patch.patch_files.count).to eq(7)
    end
  end

  describe ExternalPatch do
    subject(:patch) { described_class.new(:p1) { url "file:///my.patch" } }

    describe "#url" do
      it(:url) { expect(patch.url).to eq("file:///my.patch") }
    end

    describe "#inspect" do
      it(:inspect) { expect(patch.inspect).to eq('#<ExternalPatch: :p1 "file:///my.patch">') }
    end

    describe "#cached_download" do
      before do
        allow(patch.resource).to receive(:cached_download).and_return("/tmp/foo.tar.gz")
      end

      it(:cached_download) { expect(patch.cached_download).to eq("/tmp/foo.tar.gz") }
    end
  end

  describe StringPatch do
    let(:tmpdir) { mktmpdir }

    let!(:patch) do
      described_class.new(:p1, <<~EOS)
        Index: a/../evil
        ===================================================================
        @@ -0,0 +1 @@
        +owned
      EOS
    end

    it "applies a patch whose target stays within the source tree" do
      patch = described_class.new(:p1, <<~EOS)
        --- a/foo
        +++ b/foo
        @@ -1 +1 @@
        -old
        +new
      EOS
      (tmpdir/"source").mkpath
      (tmpdir/"source/foo").write("old\n")
      Dir.chdir(tmpdir/"source") { patch.apply }

      expect((tmpdir/"source/foo").read).to eq("new\n")
    end

    it "refuses to apply a patch whose target escapes the source tree", :aggregate_failures do
      (tmpdir/"source").mkpath
      Dir.chdir(tmpdir/"source") do
        expect { patch.apply }.to raise_error(StandardError)
      end
      expect(tmpdir/"evil").not_to exist
    end

    context "with a Perforce target" do
      let!(:patch) do
        described_class.new(:p1, <<~EOS)
          ==== a/../evil ====
          @@ -0,0 +1 @@
          +owned
        EOS
      end

      it "prevents the target from escaping the source tree", :aggregate_failures do
        (tmpdir/"source").mkpath
        Dir.chdir(tmpdir/"source") do
          expect { patch.apply }.to raise_error(StandardError)
        end
        expect(tmpdir/"evil").not_to exist
      end
    end

    context "with a standard target" do
      let!(:patch) do
        described_class.new(:p1, <<~EOS)
          --- a/../evil
          +++ b/../evil
          @@ -0,0 +1 @@
          +owned
        EOS
      end

      it "prevents the target from escaping the source tree", :aggregate_failures do
        (tmpdir/"source").mkpath
        Dir.chdir(tmpdir/"source") do
          expect { patch.apply }.to raise_error(StandardError)
        end
        expect(tmpdir/"evil").not_to exist
      end
    end

    context "with an absolute target" do
      let(:escape) { tmpdir/"evil" }

      before { (tmpdir/"source").mkpath }

      it "prevents the target from escaping the source tree", :aggregate_failures do
        patch = described_class.new(:p0, <<~EOS)
          Index: #{escape}
          ===================================================================
          @@ -0,0 +1 @@
          +owned
        EOS

        Dir.chdir(tmpdir/"source") do
          expect { patch.apply }.to raise_error(StandardError)
        end
        expect(escape).not_to exist
      end
    end

    context "with a multi-file patch containing one escaping target" do
      let!(:patch) do
        described_class.new(:p1, <<~EOS)
          --- a/decoy.c
          +++ b/decoy.c
          @@ -1 +1 @@
          -old
          +new
          Index: a/../evil
          ===================================================================
          @@ -0,0 +1 @@
          +owned
        EOS
      end

      before do
        (tmpdir/"source").mkpath
        (tmpdir/"source/decoy.c").write("old\n")
      end

      it "prevents the target from escaping the source tree", :aggregate_failures do
        Dir.chdir(tmpdir/"source") do
          expect { patch.apply }.to raise_error(StandardError)
        end
        expect(tmpdir/"evil").not_to exist
      end
    end
  end
end
