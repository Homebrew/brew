# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/pr-upload"

class PrUploadForTesting < Homebrew::DevCmd::PrUpload
  sig { override.returns(Homebrew::CLI::Parser) }
  def self.parser = Homebrew::DevCmd::PrUpload.parser

  sig { params(bottles_hash: T::Hash[String, T.anything]).void }
  def validate_transition_bottles!(bottles_hash) = check_transition_bottles!(bottles_hash)

  sig { params(bottles_hash: T::Hash[String, T.anything]).void }
  def validate_bottled_formulae!(bottles_hash) = check_bottled_formulae!(bottles_hash)

  sig { params(json_files: T::Array[String]).returns(T::Hash[String, T.anything]) }
  def merge_bottle_metadata(json_files) = bottles_hash_from_json_files(json_files, args)

  sig {
    params(bottles_hash: T::Hash[String, T.anything], manifest_sha256s: T::Hash[String, String],
           unbottled_formulae: T::Array[String]).void
  }
  def write_manifest_pins!(bottles_hash, manifest_sha256s, unbottled_formulae = [])
    pin_manifests!(bottles_hash, manifest_sha256s, unbottled_formulae)
  end
end

RSpec.describe Homebrew::DevCmd::PrUpload do
  before do
    formula_path.dirname.mkpath
    formula_path.write(formula_source)
    Formulary.enable_factory_cache!
    allow_any_instance_of(BottleTransition).to receive(:required?).and_return(true)
  end

  sig {
    returns(T::Hash[String, {
      "formula" => T::Hash[String, String],
      "bottle"  => { "root_url" => String, "rebuild" => Integer, "tags" => T::Hash[String, T::Hash[String, String]] },
    }])
  }
  let(:bottles) do
    {
      current.name => {
        "formula" => { "path" => current.path.relative_path_from(HOMEBREW_REPOSITORY).to_s, "pkg_version" => "2.0" },
        "bottle"  => {
          "root_url" => current.bottle_specification.root_url,
          "rebuild"  => 0,
          "tags"     => { "arm64_golden_gate" => { "sha256" => "a" * 64 } },
        },
      },
    }
  end

  sig { returns(Formula) }
  def current
    Formulary.from_path(formula_path)
  end

  sig { returns(String) }
  def formula_source
    <<~RUBY
      class TransitionTest < Formula
        url "https://brew.sh/transition-test-2.0.tar.gz"
        bottle do
          sha256 arm64_golden_gate: "#{"a" * 64}"
        end
      end
    RUBY
  end
  sig { returns(Pathname) }
  def formula_path
    CoreTap.instance.path/"Formula/t/transition-test.rb"
  end

  it_behaves_like "parseable arguments"

  it "keeps upload helpers private" do
    expect(described_class.private_instance_methods)
      .to include(:check_transition_bottles!, :bottles_hash_from_json_files)
  end

  describe "#check_transition_bottles!" do
    it "rejects metadata for a different package version in upload-only mode" do
      bottles.fetch(current.name).fetch("formula")["pkg_version"] = "1.0"

      expect do
        PrUploadForTesting.new(["--upload-only"]).validate_transition_bottles!(bottles)
      end.to raise_error(UsageError, /metadata does not match/)
    end

    it "rejects a different rebuild when keeping old bottles" do
      bottles.fetch(current.name).fetch("bottle")["rebuild"] = 1

      expect do
        PrUploadForTesting.new(["--keep-old", "--upload-only"]).validate_transition_bottles!(bottles)
      end.to raise_error(UsageError, /metadata does not match/)
    end

    it "rejects a bottle commit that omits the transition platform" do
      bottles
      formula_path.atomic_write(formula_source.sub("arm64_golden_gate", "arm64_tahoe"))

      expect do
        PrUploadForTesting.new([]).validate_transition_bottles!(bottles)
      end.to raise_error(UsageError, /before publishing or merging/)
    end

    context "when keeping old bottles" do
      before do
        bottles.fetch(current.name).fetch("bottle")["tags"] = { "arm64_tahoe" => { "sha256" => "a" * 64 } }
        formula_path.atomic_write(formula_source.sub("arm64_golden_gate", "arm64_tahoe"))
        Formulary.clear_cache
      end

      it "reloads retained coverage from disk" do
        Formulary.from_path(formula_path)
        formula_path.atomic_write(formula_source.sub("bottle do",
                                                     "bottle do\n    sha256 arm64_tahoe: \"#{"a" * 64}\""))

        expect { PrUploadForTesting.new(["--keep-old"]).validate_transition_bottles!(bottles) }.not_to raise_error
      end
    end

    it "identifies missing upload artifacts separately from committed coverage" do
      bottles.fetch(current.name).fetch("bottle")["tags"] = { "arm64_tahoe" => {} }

      expect do
        PrUploadForTesting.new(["--upload-only"]).validate_transition_bottles!(bottles)
      end.to raise_error(UsageError, /upload set is missing/)
    end

    it "normalises the registry organisation before comparing URLs" do
      bottles.fetch(current.name).fetch("bottle")["root_url"] = "https://ghcr.io/v2/Homebrew/core"

      expect { PrUploadForTesting.new([]).validate_transition_bottles!(bottles) }.not_to raise_error
    end

    it "skips a formula that is not enrolled" do
      allow_any_instance_of(BottleTransition).to receive(:required?).and_return(false)
      bottles.fetch(current.name).fetch("bottle")["tags"] = {}

      expect { PrUploadForTesting.new([]).validate_transition_bottles!(bottles) }.not_to raise_error
    end

    context "when the formula belongs to another tap" do
      before do
        stub_const("HOMEBREW_MACOS_NEWEST_SUPPORTED", "26")
        allow(current).to receive(:tap).and_return(Tap.fetch("user/test"))
        allow(Formulary).to receive(:from_path).and_call_original
        allow(Formulary).to receive(:from_path)
          .with(HOMEBREW_REPOSITORY/bottles.fetch(current.name).fetch("formula").fetch("path"))
          .and_return(current)
      end

      it "does not apply the core transition policy" do
        allow_any_instance_of(BottleTransition).to receive(:required?).and_call_original
        bottles.fetch(current.name).fetch("bottle")["tags"] = {}

        expect { PrUploadForTesting.new([]).validate_transition_bottles!(bottles) }.not_to raise_error
      end
    end
  end

  describe "#pin_manifests!" do
    sig { returns(T::Hash[String, String]) }
    let(:manifest_sha256s) { { current.name => "b" * 64 } }

    it "logs the formula and manifest digest in debug mode" do
      command = PrUploadForTesting.new(["--debug", "--no-commit"])
      allow(Context).to receive(:current).and_return(command.args.context)

      expect { command.write_manifest_pins!(bottles, manifest_sha256s) }
        .to output(/transition-test: manifest_sha256 "#{"b" * 64}"/).to_stderr
    end

    it "pins the image index above the bottle checksums" do
      PrUploadForTesting.new(["--no-commit"]).write_manifest_pins!(bottles, manifest_sha256s)

      expect(formula_path.read)
        .to include(%Q(  bottle do\n    manifest_sha256 "#{"b" * 64}"\n    sha256 arm64_golden_gate:))
    end

    it "pins the image index in a dry run, like the rest of the bottle block it writes" do
      PrUploadForTesting.new(["--dry-run", "--no-commit"]).write_manifest_pins!(bottles, manifest_sha256s)

      expect(formula_path.read).to include(%Q(manifest_sha256 "#{"b" * 64}"))
    end

    it "pins the image index below the rebuild" do
      formula_path.atomic_write(formula_source.sub("bottle do", "bottle do\n    rebuild 1"))

      PrUploadForTesting.new(["--no-commit"]).write_manifest_pins!(bottles, manifest_sha256s)

      expect(formula_path.read).to include(%Q(    rebuild 1\n    manifest_sha256 "#{"b" * 64}"\n    sha256 ))
    end

    it "leaves the bottle block of an image that was not built unpinned" do
      PrUploadForTesting.new(["--no-commit"]).write_manifest_pins!(bottles, {})

      expect(formula_path.read).to eq(formula_source)
    end

    context "when the metadata names a symlink to the formula" do
      sig { returns(Pathname) }
      let(:link) { mktmpdir/"transition-test.rb" }

      before do
        link.make_symlink(formula_path)
        bottles.fetch(current.name).fetch("formula")["path"] = link.to_s
        allow(Utils::Git).to receive_messages(set_name_email!: nil, setup_gpg!: nil)
      end

      it "commits the installed formula from its directory", :aggregate_failures do
        expect(SystemCommand).to receive(:safe_system).with("git", "commit", any_args, "--", formula_path) do
          expect(Pathname.pwd).to eq(formula_path.parent.realpath)
        end

        PrUploadForTesting.new([]).write_manifest_pins!(bottles, manifest_sha256s)
      end

      it "pins the installed formula and leaves the link in place", :aggregate_failures do
        PrUploadForTesting.new(["--no-commit"]).write_manifest_pins!(bottles, manifest_sha256s)

        expect(link).to be_a_symlink.and have_attributes(readlink: formula_path)
        expect(formula_path.read).to include(%Q(manifest_sha256 "#{"b" * 64}"))
      end
    end

    context "when committing" do
      before do
        allow(Utils::Git).to receive_messages(set_name_email!: nil, setup_gpg!: nil)
      end

      it "commits the pinned bottle block as an update" do
        expect(SystemCommand).to receive(:safe_system)
          .with("git", "commit", "--no-edit", "--verbose", "--message=transition-test: update 2.0 bottle.",
                "--", formula_path)

        PrUploadForTesting.new([]).write_manifest_pins!(bottles, manifest_sha256s)
      end

      it "commits the first bottle block of a formula as an addition" do
        expect(SystemCommand).to receive(:safe_system)
          .with("git", "commit", "--no-edit", "--verbose", "--message=transition-test: add 2.0 bottle.",
                "--", formula_path)

        PrUploadForTesting.new([]).write_manifest_pins!(bottles, manifest_sha256s, [current.name])
      end
    end

    context "when only uploading" do
      it "accepts a committed bottle block that pins the image index" do
        formula_path.atomic_write(formula_source.sub("bottle do", %Q(bottle do\n    manifest_sha256 "#{"b" * 64}")))

        expect { PrUploadForTesting.new(["--upload-only"]).write_manifest_pins!(bottles, manifest_sha256s) }
          .not_to raise_error
      end

      it "rejects a committed bottle block that pins another image index" do
        formula_path.atomic_write(formula_source.sub("bottle do", %Q(bottle do\n    manifest_sha256 "#{"c" * 64}")))

        expect { PrUploadForTesting.new(["--upload-only"]).write_manifest_pins!(bottles, manifest_sha256s) }
          .to raise_error(SystemExit).and output(/pins manifest #{"c" * 64}/).to_stderr
      end

      it "accepts a pinned bottle block whose image is already uploaded, so was not built" do
        formula_path.atomic_write(formula_source.sub("bottle do", %Q(bottle do\n    manifest_sha256 "#{"b" * 64}")))

        expect { PrUploadForTesting.new(["--upload-only"]).write_manifest_pins!(bottles, {}) }.not_to raise_error
      end

      it "does not pin a committed bottle block" do
        PrUploadForTesting.new(["--upload-only"]).write_manifest_pins!(bottles, manifest_sha256s)

        expect(formula_path.read).to eq(formula_source)
      end

      it "rejects a source outside its installed tap before evaluating Ruby" do
        path = mktmpdir/"untrusted.rb"
        path.write('raise "Untrusted formula evaluated"')
        bottles.fetch("transition-test").fetch("formula")["path"] = path.to_s

        expect { PrUploadForTesting.new(["--upload-only"]).write_manifest_pins!(bottles, {}) }
          .to raise_error(UsageError, /installed tap formula/)
      end
    end
  end

  context "when metadata selects a source outside its installed tap" do
    before do
      path = mktmpdir/"transition-test.rb"
      path.write(formula_source)
      bottles.fetch(current.name).fetch("formula")["path"] = path.relative_path_from(HOMEBREW_REPOSITORY).to_s
      formula_path.atomic_write(formula_source.sub("2.0", "1.0").sub(/    bottle do.*?    end\n/m, ""))
      Formulary.clear_cache
    end

    it "rejects the source before checking its version" do
      expect { PrUploadForTesting.new([]).validate_bottled_formulae!(bottles) }
        .to raise_error(UsageError, /installed tap formula/)
    end

    it "rejects the source before checking transition coverage in upload-only mode" do
      allow_any_instance_of(BottleTransition).to receive(:required?) { |_, formula| formula.path != formula_path }
      bottles.fetch("transition-test").fetch("bottle")["tags"] = { "arm64_tahoe" => { "sha256" => "a" * 64 } }

      expect { PrUploadForTesting.new(["--upload-only"]).validate_transition_bottles!(bottles) }
        .to raise_error(UsageError, /installed tap formula/)
    end
  end

  context "with an absolute artifact path" do
    before do
      path = mktmpdir/"untrusted.rb"
      path.write('raise "Untrusted formula evaluated"')
      bottles.fetch("transition-test").fetch("formula")["path"] = path.to_s
    end

    it "rejects the path before evaluating Ruby" do
      expect { PrUploadForTesting.new([]).validate_bottled_formulae!(bottles) }
        .to raise_error(UsageError, /installed tap formula/)
    end
  end

  context "with a symlink escaping the tap" do
    before do
      bottles
      path = mktmpdir/"transition-test.rb"
      path.write('raise "Untrusted formula evaluated"')
      formula_path.unlink
      formula_path.make_symlink(path)
      Formulary.clear_cache
    end

    it "rejects the path before evaluating Ruby" do
      expect { PrUploadForTesting.new([]).validate_bottled_formulae!(bottles) }
        .to raise_error(UsageError, /installed tap formula/)
    end
  end

  describe "#run" do
    sig { returns(String) }
    let(:github_releases_url) { "https://github.com/user/homebrew-tap/releases/download/transition-test-2.0" }

    sig { params(root_url: String, mode: T.nilable(String), bundle_file: String).void }
    def upload_with_bundles(root_url, mode = "--upload-only", bundle_file = "attestation.json")
      bottles.fetch(current.name).fetch("bottle")["root_url"] = root_url
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
      allow(Utils::BrewCommand).to receive(:run!).and_raise("`brew bottle` has rewritten the formula")
      mktmpdir.cd do
        Pathname("transition-test.bottle.json").write(JSON.generate(bottles))
        Pathname("attestation.json").write("first bundle\n\nsecond bundle\n")
        PrUploadForTesting.new([*mode, "--attestation-bundle=#{bundle_file}"]).run
      end
    end

    it "gives GitHub Packages each bundle in the `--attestation-bundle` file" do
      github_packages = instance_double(GitHubPackages)
      allow(GitHubPackages).to receive(:new).and_return(github_packages)
      expect(github_packages).to receive(:upload_bottles)
        .with(anything, hash_including(attestation_bundles: ["first bundle", "second bundle"]))

      upload_with_bundles("https://ghcr.io/v2/homebrew/core")
    end

    context "with untrusted bottle directory contents" do
      sig { returns(Pathname) }
      let(:directory) { mktmpdir }

      before do
        allow(GitHubPackages).to receive(:new).and_return(instance_double(GitHubPackages, upload_bottles: nil))
        allow(Utils::GemSetup).to receive(:install_bundler_gems!)
        allow(Utils::BrewCommand).to receive(:run!)
      end

      sig { returns(T::Hash[String, String]) }
      def tag = bottles.fetch(current.name).fetch("bottle").fetch("tags").fetch("arm64_golden_gate")

      sig { params(mode: String, filename: String).void }
      def upload(mode, filename: "transition-test.bottle.json")
        directory.cd do
          Pathname(filename).write(JSON.generate(bottles))
          PrUploadForTesting.new([mode]).run
        end
      end

      it "rejects a symlink before merging bottles" do
        allow(Utils::BrewCommand).to receive(:run!).and_raise("Unexpected bottle merge")
        (directory/"user").make_symlink("missing")

        expect { upload("--no-commit") }.to raise_error(UsageError, /user/)
      end

      it "rejects a local filename with a directory when only uploading" do
        tag["local_filename"] = "subdir/marker.tar.gz"

        expect { upload("--upload-only") }.to raise_error(UsageError, %r{subdir/marker.tar.gz})
      end

      it "checks the local filename again after merging bottles" do
        allow(Utils::BrewCommand).to receive(:run!) do
          tag["local_filename"] = "../marker.tar.gz"
          Pathname("transition-test.bottle.json").write(JSON.generate(bottles))
        end

        expect { upload("--no-commit") }.to raise_error(UsageError, %r{\.\./marker.tar.gz})
      end

      it "separates file names from bottle options" do
        expect(Utils::BrewCommand).to receive(:run!)
          .with("bottle", "--merge", "--write", "--no-commit", "--", "--marker.bottle.json")

        upload("--no-commit", filename: "--marker.bottle.json")
      end
    end

    context "when an image is already uploaded, so is not built" do
      before do
        github_packages = instance_double(GitHubPackages)
        allow(GitHubPackages).to receive(:new).and_return(github_packages)
        allow(github_packages).to receive(:upload_bottles).and_yield({}, { "transition-test" => "b" * 64 })
        allow(Utils::GemSetup).to receive(:install_bundler_gems!)
        allow(Utils::BrewCommand).to receive(:run!)
      end

      sig { params(mode: String).void }
      def upload(mode)
        mktmpdir.cd do
          Pathname("transition-test.bottle.json").write(JSON.generate(bottles))
          PrUploadForTesting.new([mode]).run
        end
      end

      it "pins the image index found in the bottle block written for it" do
        upload("--no-commit")

        expect(formula_path.read).to include(%Q(manifest_sha256 "#{"b" * 64}"))
      end

      it "does not hold a committed bottle block to it when only uploading" do
        formula_path.atomic_write(formula_source.sub("bottle do", %Q(bottle do\n    manifest_sha256 "#{"c" * 64}")))

        expect { upload("--upload-only") }.not_to raise_error
      end
    end

    it "refuses bundles for bottles uploaded to GitHub Releases, which cannot publish them" do
      expect { upload_with_bundles(github_releases_url) }
        .to raise_error(SystemExit).and output(/only supported for GitHub Packages/).to_stderr
    end

    it "refuses bundles for GitHub Releases before `brew bottle` rewrites the formula" do
      expect { upload_with_bundles(github_releases_url, nil) }
        .to raise_error(SystemExit).and output(/only supported for GitHub Packages/).to_stderr
    end

    it "refuses bundles for GitHub Releases in a dry run" do
      expect { upload_with_bundles(github_releases_url, "--dry-run") }
        .to raise_error(SystemExit).and output(/only supported for GitHub Packages/).to_stderr
    end

    it "fails on a missing bundle file before `brew bottle` rewrites the formula" do
      expect { upload_with_bundles("https://ghcr.io/v2/homebrew/core", nil, "mistyped.json") }
        .to raise_error(Errno::ENOENT)
    end
  end

  describe "#bottles_hash_from_json_files" do
    sig { returns(PrUploadForTesting) }
    let(:command) { PrUploadForTesting.new([]) }

    context "with equivalent registry URLs across platform records" do
      sig { returns(Pathname) }
      let(:directory) { mktmpdir }

      sig { returns(Pathname) }
      def first_json = directory/"first.bottle.json"

      it "accepts the URLs" do
        second_json = directory/"second.bottle.json"
        first_json.write(JSON.generate(bottles))
        bottles.fetch(current.name).fetch("bottle")["root_url"] = "https://ghcr.io/v2/Homebrew/homebrew-core"
        second_json.write(JSON.generate(bottles))

        expect { command.merge_bottle_metadata([first_json.to_s, second_json.to_s]) }.not_to raise_error
      end
    end

    context "with mixed package versions" do
      sig { returns(Pathname) }
      subject(:new_json) { directory/"new.bottle.json" }

      sig { returns(Pathname) }
      let(:directory) { mktmpdir }

      sig { returns(Pathname) }
      def old_json = directory/"old.bottle.json"

      before do
        new_json.write(JSON.generate(bottles))
        bottles.fetch(current.name).fetch("formula")["pkg_version"] = "1.0"
        old_json.write(JSON.generate(bottles))
      end

      it "rejects the metadata before merging" do
        expect { command.merge_bottle_metadata([old_json.to_s, new_json.to_s]) }
          .to raise_error(UsageError, /Inconsistent bottle metadata/)
      end
    end
  end
end
