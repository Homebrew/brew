# typed: true
# frozen_string_literal: true

require "formula"

RSpec.describe "patching", type: :system do
  def noop_patch
    ["file://#{patch_fixture("noop-a")}", patch_fixture_sha256("noop-a")]
  end

  let(:formula_subclass) do
    Class.new(Formula) do
      extend Test::Helper::Fixtures

      T.bind(self, T.all(T.class_of(Formula), Test::Helper::Fixtures))

      url "file://#{tarball_fixture("testball-0.1.tbz")}"
      sha256 tarball_fixture_sha256("testball-0.1.tbz")
    end
  end

  let(:local_patch_tap) { Tap.fetch("homebrew", "local-patch-test") }
  let(:local_patch_formula) do
    formula(path: local_patch_tap.path/"Formula/testball.rb", tap: local_patch_tap) do
      T.bind(self, T.class_of(Formula))
      patch do
        file "patches/noop-a.diff"
      end
    end
  end

  def formula(name = "formula_name", path: Formulary.core_path(name), spec: :stable, alias_path: nil, tap: nil,
              &block)
    formula_subclass.class_eval(&block)
    formula_subclass.new(name, path, spec, alias_path:, tap:)
  end

  matcher :be_patched do
    match do |formula|
      formula.brew do
        formula.patch
        s = File.read("libexec/NOOP")
        expect(s).not_to include("NOOP"), "libexec/NOOP was not patched as expected"
        expect(s).to include("ABCD"), "libexec/NOOP was not patched as expected"
      end
    end
  end

  matcher :be_patched_with_homebrew_prefix do
    match do |formula|
      formula.brew do
        formula.patch
        s = File.read("libexec/NOOP")
        expect(s).not_to include("NOOP"), "libexec/NOOP was not patched as expected"
        expect(s).not_to include("@@HOMEBREW_PREFIX@@"), "libexec/NOOP was not patched as expected"
        expect(s).to include(HOMEBREW_PREFIX.to_s), "libexec/NOOP was not patched as expected"
      end
    end
  end

  matcher :have_its_resource_patched do
    match do |formula|
      formula.brew do
        formula.resources.first.stage Pathname.pwd/"resource_dir"
        s = File.read("resource_dir/libexec/NOOP")
        expect(s).not_to include("NOOP"), "libexec/NOOP was not patched as expected"
        expect(s).to include("ABCD"), "libexec/NOOP was not patched as expected"
      end
    end
  end

  matcher :be_sequentially_patched do
    match do |formula|
      formula.brew do
        formula.patch
        s = File.read("libexec/NOOP")
        expect(s).not_to include("NOOP"), "libexec/NOOP was not patched as expected"
        expect(s).not_to include("ABCD"), "libexec/NOOP was not patched as expected"
        expect(s).to include("1234"), "libexec/NOOP was not patched as expected"
      end
    end
  end

  matcher :miss_apply do
    match do |formula|
      expect do
        formula.brew do
          formula.patch
        end
      end.to raise_error(MissingApplyError)
    end
  end

  describe "single patch dsl" do
    let(:patched_formula) do
      patch_url, patch_sha256 = noop_patch

      formula do
        T.bind(self, T.class_of(Formula))
        patch do
          url patch_url
          sha256 patch_sha256
        end
      end
    end

    it "applies the patch" do
      expect(patched_formula).to be_patched
    end
  end

  context "with an invalid checksum for a cached patch" do
    let(:f) do
      patch_url = "file://#{patch_fixture("noop-a")}"

      formula do
        T.bind(self, T.class_of(Formula))
        patch do
          url patch_url
          sha256 "0" * 64
        end
      end
    end

    specify "external_patch_dsl_rejects_unverified_cached_download", :aggregate_failures do
      external_patch = f.stable.patches.last
      external_patch.cached_download.dirname.mkpath
      FileUtils.cp patch_fixture("noop-a"), external_patch.cached_download

      expect { f.brew(fetch: false) { |formula, _| formula.patch } }.to raise_error(ChecksumMismatchError)
      expect(external_patch.cached_download).not_to exist
    ensure
      external_patch.clear_cache
    end
  end

  specify "local_patch_dsl_resolves_path_loaded_formulae_from_formula_directory" do
    patched_formula = formula(path: fixture("testball.rb")) do
      T.bind(self, T.class_of(Formula))
      patch { file "patches/noop-a.diff" }
    end

    expect(patched_formula).to be_patched
  end

  describe "local patch dsl with directory" do
    let(:patched_formula) do
      formula(path: fixture("testball.rb")) do
        T.bind(self, T.class_of(Formula))
        patch do
          file "patches/noop-b.diff"
          directory "libexec"
        end
      end
    end

    it "applies the patch" do
      expect(patched_formula).to be_patched
    end
  end

  describe "local patch dsl with strip" do
    let(:patched_formula) do
      formula(path: fixture("testball.rb")) do
        T.bind(self, T.class_of(Formula))
        patch :p0 do
          file "patches/noop-b.diff"
        end
      end
    end

    it "applies the patch" do
      expect(patched_formula).to be_patched
    end
  end

  specify "local_patch_dsl_with_homebrew_prefix" do
    patched_formula = formula(path: fixture("testball.rb")) do
      T.bind(self, T.class_of(Formula))
      patch { file "patches/noop-d.diff" }
    end

    expect(patched_formula).to be_patched_with_homebrew_prefix
  end

  context "with a tapped formula" do
    before do
      (local_patch_tap.path/"Formula").mkpath
      (local_patch_tap.path/"patches").mkpath
      FileUtils.cp patch_fixture("noop-a"), local_patch_tap.path/"patches/noop-a.diff"
    end

    after { FileUtils.rm_rf local_patch_tap.path }

    specify "resolves a local patch from the tap root" do
      expect(local_patch_formula).to be_patched
    end
  end

  context "with a missing local patch" do
    let(:f) do
      formula(path: fixture("testball.rb")) do
        T.bind(self, T.class_of(Formula))
        patch { file "patches/missing.diff" }
      end
    end

    specify "fails to load the patch" do
      expect { f.stable.patches.last.contents }
        .to raise_error(ArgumentError, "Patch file does not exist: patches/missing.diff")
    end
  end

  specify "local_patch_dsl_directory_fail" do
    f = formula(path: fixture("testball.rb")) do
      T.bind(self, T.class_of(Formula))
      patch { file "patches" }
    end

    expect { f.stable.patches.last.contents }.to raise_error(ArgumentError, "Patch file must be a file: patches")
  end

  context "with a symlink outside the tap" do
    let(:f) do
      tmpdir = mktmpdir
      repository = tmpdir/"repository"
      repository.mkpath
      FileUtils.cp patch_fixture("noop-a"), tmpdir/"outside.diff"
      FileUtils.ln_s tmpdir/"outside.diff", repository/"escape.diff"

      formula(path: repository/"testball.rb") do
        T.bind(self, T.class_of(Formula))
        patch { file "escape.diff" }
      end
    end

    specify "rejects the local patch" do
      expect { f.stable.patches.last.contents }
        .to raise_error(ArgumentError, "Patch file must be within the formula repository.")
    end
  end

  context "with a symlink outside an API source checkout" do
    let(:f) do
      repository = HOMEBREW_CACHE/"api-source/homebrew/core/0123abc"
      repository.mkpath
      outside = mktmpdir/"outside.diff"
      FileUtils.cp patch_fixture("noop-a"), outside
      FileUtils.ln_s outside, repository/"escape.diff"

      formula(path: repository/"Formula/testball.rb") do
        T.bind(self, T.class_of(Formula))
        patch { file "escape.diff" }
      end
    end

    specify "rejects the local patch when there is no download cache" do
      expect { f.stable.patches.last.contents }
        .to raise_error(ArgumentError, "Patch file must be within the formula repository.")
    end
  end

  context "with a resource" do
    let(:f) do
      resource_url = "file://#{tarball_fixture("testball-0.1.tbz")}"
      resource_sha256 = tarball_fixture_sha256("testball-0.1.tbz")
      patch_url, patch_sha256 = noop_patch

      formula do
        T.bind(self, T.class_of(Formula))
        resource "some_resource" do
          url resource_url
          sha256 resource_sha256

          patch do
            url patch_url
            sha256 patch_sha256
          end
        end
      end
    end

    specify "applies a single patch" do
      expect(f).to have_its_resource_patched
    end
  end

  describe "single patch dsl with directory" do
    let(:patched_formula) do
      patch_url = "file://#{patch_fixture("noop-b")}"
      patch_sha256 = patch_fixture_sha256("noop-b")

      formula do
        T.bind(self, T.class_of(Formula))
        patch do
          url patch_url
          sha256 patch_sha256
          directory "libexec"
        end
      end
    end

    it "applies the patch" do
      expect(patched_formula).to be_patched
    end
  end

  describe "single patch dsl outside of a build" do
    let(:patched_formula) do
      patch_url, patch_sha256 = noop_patch

      formula do
        T.bind(self, T.class_of(Formula))
        patch do
          url patch_url
          sha256 patch_sha256
        end
      end
    end

    it "fetches the patch that was not downloaded before applying it" do
      noop = write_test_file(mktmpdir/"libexec/NOOP", "#!/bin/bash\necho NOOP")

      noop.dirname.parent.cd { patched_formula.patch }

      expect(noop.read).to eq("#!/bin/bash\necho ABCD")
    end
  end

  describe "single patch dsl with apply" do
    let(:patched_formula) do
      patch_url = "file://#{tarball_fixture("testball-0.1-patches.tgz")}"
      patch_sha256 = tarball_fixture_sha256("testball-0.1-patches.tgz")

      formula do
        T.bind(self, T.class_of(Formula))
        patch do
          url patch_url
          sha256 patch_sha256
          apply "noop-a.diff"
        end
      end
    end

    it "applies the patch" do
      expect(patched_formula).to be_patched
    end
  end

  describe "single patch dsl with sequential apply" do
    let(:patched_formula) do
      patch_url = "file://#{tarball_fixture("testball-0.1-patches.tgz")}"
      patch_sha256 = tarball_fixture_sha256("testball-0.1-patches.tgz")

      formula do
        T.bind(self, T.class_of(Formula))
        patch do
          url patch_url
          sha256 patch_sha256
          apply "noop-a.diff", "noop-c.diff"
        end
      end
    end

    it "applies the patch" do
      expect(patched_formula).to be_sequentially_patched
    end
  end

  describe "single patch dsl with strip" do
    let(:patched_formula) do
      patch_url, patch_sha256 = noop_patch

      formula do
        T.bind(self, T.class_of(Formula))
        patch :p1 do
          url patch_url
          sha256 patch_sha256
        end
      end
    end

    it "applies the patch" do
      expect(patched_formula).to be_patched
    end
  end

  context "with strip and apply options" do
    let(:external_patch) do
      patch_url = "file://#{tarball_fixture("testball-0.1-patches.tgz")}"
      patch_sha256 = tarball_fixture_sha256("testball-0.1-patches.tgz")

      formula do
        T.bind(self, T.class_of(Formula))
        patch :p1 do
          url patch_url
          sha256 patch_sha256
          apply "noop-a.diff"
        end
      end.stable.patches.last
    end

    specify "applies a single patch", :aggregate_failures do
      expect(external_patch).to have_attributes(strip: :p1, patch_files: ["noop-a.diff"])
      external_patch.fetch
      external_patch.resource.unpack { expect(Pathname.pwd/external_patch.patch_files.fetch(0)).to be_a_file }
    end
  end

  describe "single patch dsl with incorrect strip" do
    let(:test_formula) do
      patch_url, patch_sha256 = noop_patch

      formula do
        T.bind(self, T.class_of(Formula))
        patch :p0 do
          url patch_url
          sha256 patch_sha256
        end
      end
    end

    it "rejects the patch" do
      expect do
        test_formula.brew { |formula, _staging| formula.patch }
      end.to raise_error(BuildError)
    end
  end

  describe "single patch dsl with incorrect strip with apply" do
    let(:test_formula) do
      patch_url = "file://#{tarball_fixture("testball-0.1-patches.tgz")}"
      patch_sha256 = tarball_fixture_sha256("testball-0.1-patches.tgz")

      formula do
        T.bind(self, T.class_of(Formula))
        patch :p0 do
          url patch_url
          sha256 patch_sha256
          apply "noop-a.diff"
        end
      end
    end

    it "rejects the patch" do
      expect do
        test_formula.brew { |formula, _staging| formula.patch }
      end.to raise_error(BuildError)
    end
  end

  describe "patch p0 dsl" do
    let(:patched_formula) do
      patch_url = "file://#{patch_fixture("noop-b")}"
      patch_sha256 = patch_fixture_sha256("noop-b")

      formula do
        T.bind(self, T.class_of(Formula))
        patch :p0 do
          url patch_url
          sha256 patch_sha256
        end
      end
    end

    it "applies the patch" do
      expect(patched_formula).to be_patched
    end
  end

  describe "patch p0 dsl with apply" do
    let(:patched_formula) do
      patch_url = "file://#{tarball_fixture("testball-0.1-patches.tgz")}"
      patch_sha256 = tarball_fixture_sha256("testball-0.1-patches.tgz")

      formula do
        T.bind(self, T.class_of(Formula))
        patch :p0 do
          url patch_url
          sha256 patch_sha256
          apply "noop-b.diff"
        end
      end
    end

    it "applies the patch" do
      expect(patched_formula).to be_patched
    end
  end

  describe "patch string" do
    let(:patched_formula) do
      patch_contents = File.read(patch_fixture("noop-a"))

      formula do
        T.bind(self, T.class_of(Formula))
        patch patch_contents
      end
    end

    it "applies the patch" do
      expect(patched_formula).to be_patched
    end
  end

  describe "patch string with strip" do
    let(:patched_formula) do
      patch_contents = File.read(patch_fixture("noop-b"))

      formula do
        T.bind(self, T.class_of(Formula))
        patch :p0, patch_contents
      end
    end

    it "applies the patch" do
      expect(patched_formula).to be_patched
    end
  end

  describe "single patch dsl missing apply fail" do
    let(:patched_formula) do
      patch_url = "file://#{tarball_fixture("testball-0.1-patches.tgz")}"
      patch_sha256 = tarball_fixture_sha256("testball-0.1-patches.tgz")

      formula do
        T.bind(self, T.class_of(Formula))
        patch do
          url patch_url
          sha256 patch_sha256
        end
      end
    end

    it "requires an explicit file" do
      expect(patched_formula).to miss_apply
    end
  end

  describe "single patch dsl with apply enoent fail" do
    let(:test_formula) do
      patch_url = "file://#{tarball_fixture("testball-0.1-patches.tgz")}"
      patch_sha256 = tarball_fixture_sha256("testball-0.1-patches.tgz")

      formula do
        T.bind(self, T.class_of(Formula))
        patch do
          url patch_url
          sha256 patch_sha256
          apply "patches/noop-a.diff"
        end
      end
    end

    it "rejects the patch" do
      expect do
        test_formula.brew { |formula, _staging| formula.patch }
      end.to raise_error(Errno::ENOENT)
    end
  end

  describe "patch dsl with homebrew prefix" do
    let(:patched_formula) do
      patch_url = "file://#{patch_fixture("noop-d")}"
      patch_sha256 = patch_fixture_sha256("noop-d")

      formula do
        T.bind(self, T.class_of(Formula))
        patch do
          url patch_url
          sha256 patch_sha256
        end
      end
    end

    it "applies the patch" do
      expect(patched_formula).to be_patched_with_homebrew_prefix
    end
  end
end
