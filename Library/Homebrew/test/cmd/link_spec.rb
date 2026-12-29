# typed: true
# frozen_string_literal: true

require "cmd/link"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::Link do
  let(:cask) { Cask::CaskLoader.from_path(cask_path("with-binary")) }

  let(:cmd) { described_class.new(["--cask", "with-binary"]) }

  it_behaves_like "parseable arguments"

  def link_command(keg, *flags, keg_only:)
    cmd = described_class.new([*flags, keg.name])
    allow(cmd.args.named).to receive(:to_kegs_to_casks).and_return([[keg], []])
    allow(Formulary).to receive(:keg_only?).with(keg.rack).and_return(keg_only)
    allow(keg).to receive(:lock).and_yield
    cmd
  end

  context "when linking a Formula" do
    let!(:test_formula) { formula("testball", url: "foo-1.0") }

    let(:keg) { instance_double(Keg, rack: HOMEBREW_CELLAR/"testball", linked?: false, name: "testball") }

    it "uses formula-aware conflict handling", :aggregate_failures do
      cmd = link_command(keg, keg_only: false)
      allow(keg).to receive(:to_formula).and_return(test_formula)
      expect(Homebrew::Unlink).to receive(:unlink_link_overwrite_formulae).with(test_formula, verbose: false)
      expect(keg).to receive(:link).with(dry_run: false, verbose: false, overwrite: false).and_return(1)

      expect { cmd.run }.to output(/Linking .*1 symlinks created\./).to_stdout
    end
  end

  context "with an installed keg" do
    let(:keg) { install_keg }
    let(:linked_file) { HOMEBREW_PREFIX/"bin/testball" }

    def install_keg(version = "1.0", files: ["bin/testball"])
      prefix = HOMEBREW_CELLAR/"testball"/version
      files.each do |file|
        (prefix/file).dirname.mkpath
        FileUtils.touch prefix/file
      end
      Keg.new(prefix)
    end

    it "links a keg whose formula is no longer available", :aggregate_failures do
      expect { link_command(keg, keg_only: false).run }.to output("Linking #{keg}... 1 symlinks created.\n").to_stdout
      expect(linked_file).to be_a_symlink
    end

    it "explains how to relink an already linked keg" do
      keg.link

      expect { link_command(keg, keg_only: false).run }
        .to output("To relink, run:\n  brew unlink testball && brew link testball\n").to_stdout
        .and output(/Already linked: #{keg}/).to_stderr
    end

    it "lists the files it would link with --dry-run without linking them", :aggregate_failures do
      expect { link_command(keg, "--dry-run", keg_only: false).run }
        .to output("Would link:\n#{linked_file}\n").to_stdout
      expect(linked_file).not_to exist
    end

    it "lists the files it would remove with --dry-run --overwrite", :aggregate_failures do
      linked_file.dirname.mkpath
      FileUtils.touch linked_file

      expect { link_command(keg, "--dry-run", "--overwrite", keg_only: false).run }
        .to output("Would remove:\n#{linked_file}\n").to_stdout
      expect(linked_file).not_to be_a_symlink
    end

    it "fails when a file it would link already exists" do
      linked_file.dirname.mkpath
      FileUtils.touch linked_file

      expect { link_command(keg, keg_only: false).run }
        .to raise_error(Keg::ConflictError).and output("Linking #{keg}... \n").to_stdout
    end

    context "with --HEAD" do
      it "links the HEAD keg rather than the stable one", :aggregate_failures do
        keg
        head_keg = install_keg("HEAD-1234567")

        expect { described_class.new(["--HEAD", "testball"]).run }.to output(/Linking #{head_keg}\.\.\. /).to_stdout
        expect(linked_file.realpath).to eq((head_keg/"bin/testball").realpath)
      end

      it "warns when no HEAD keg is installed", :aggregate_failures do
        keg

        expect { described_class.new(["--HEAD", "testball"]).run }
          .to output(/No HEAD keg installed for testball\nTo install, run:\n  brew install --HEAD testball/).to_stderr
        expect(linked_file).not_to exist
      end
    end

    context "when its formula is keg-only" do
      let(:keg) { install_keg(files: ["bin/testball", "sbin/testballd"]) }
      let(:path_instructions) do
        a_string_including("To put testball first in your PATH, run:")
          .and(including("#{HOMEBREW_PREFIX}/opt/testball/bin"))
          .and(including("#{HOMEBREW_PREFIX}/opt/testball/sbin"))
      end

      it "refuses to link without --force and explains how to add it to PATH", :aggregate_failures do
        expect { link_command(keg, keg_only: true).run }
          .to output(path_instructions).to_stdout
          .and output(/testball is keg-only and must be linked with `--force`\./).to_stderr
        expect(linked_file).not_to exist
      end

      it "links with --force and explains how to add it to PATH", :aggregate_failures do
        ENV.delete("HOMEBREW_DEVELOPER")

        expect { link_command(keg, "--force", keg_only: true).run }
          .to output(a_string_including("symlinks created.").and(path_instructions)).to_stdout
        expect(linked_file).to be_a_symlink
      end

      it "explains how to add it to PATH with --dry-run" do
        expect { link_command(keg, "--dry-run", keg_only: true).run }.to output(path_instructions).to_stdout
      end

      it "suggests --force to relink an already linked keg" do
        keg.link

        expect { link_command(keg, keg_only: true).run }
          .to output(/brew unlink testball && brew link --force testball/).to_stdout
      end

      it "does not link over macOS software in the default prefix", :aggregate_failures, :needs_macos do
        stub_const("HOMEBREW_DEFAULT_PREFIX", HOMEBREW_PREFIX.to_s)
        provided_by_macos = formula("testball", url: "https://brew.sh/testball-1.0.tar.gz") do
          T.bind(self, T.class_of(Formula))
          keg_only :provided_by_macos
        end
        allow(keg).to receive(:to_formula).and_return(provided_by_macos)

        expect { link_command(keg, "--force", keg_only: true).run }.to output(
          /Did not link testball because it would override software provided by macOS\.\nTo put testball first/,
        ).to_stderr
        expect(linked_file).not_to exist
      end
    end
  end

  it "links a given Cask's symlinked artifacts", :aggregate_failures, :cask do
    InstallHelper.install_without_artifacts_with_caskfile(cask)
    allow(cmd.args.named).to receive(:to_kegs_to_casks).and_return([[], [cask]])

    expect { cmd.run }.to output(/Linking Binary 'binary'/).to_stdout
    expect(cask.config.binarydir/"binary").to be_a_symlink
  end

  it "refuses to link a Cask over an existing file before linking anything", :cask do
    InstallHelper.install_without_artifacts_with_caskfile(cask)
    cask.config.binarydir.mkpath
    FileUtils.touch cask.config.binarydir/"binary"
    allow(cmd.args.named).to receive(:to_kegs_to_casks).and_return([[], [cask]])

    expect { cmd.run }.to raise_error(Cask::CaskError, /brew link --cask --overwrite with-binary/)
  end

  it "fails for a Cask whose installed caskfile cannot be loaded", :cask, :no_api do
    InstallHelper.stub_cask_installation(cask)
    cask.installed_caskfile&.write("not json")

    expect { cmd.run }.to raise_error(Cask::CaskUnreadableError, /try reinstalling it/)
  end

  context "with an installed formula" do
    before do
      setup_test_formula "testball", tab_attributes: { installed_on_request: true }
      Formula["testball"].any_installed_keg&.unlink
      Formula["testball"].bin.mkpath
      FileUtils.touch Formula["testball"].bin/"testfile"
    end

    it "links the given formula", :aggregate_failures, :integration_test do
      expect { brew "link", "testball" }.to output(/Linking/).to_stdout.and not_to_output.to_stderr.and be_a_success
      expect(HOMEBREW_PREFIX/"bin/testfile").to be_a_file
    end
  end

  test_each_hash({
    "@-versioned" => "testball-link-output@1.0",
    "-full"       => "testball-link-output-full",
  }) do |formula_type, formula_name|
    context "with a #{formula_type} formula" do
      let(:keg) { instance_double(Keg) }

      before do
        test_formula = formula(formula_name, url: "https://brew.sh/#{formula_name}-1.0") do
          T.bind(self, T.class_of(Formula))
          keg_only :versioned_formula

          def caveats = "unexpected caveat output"

          def post_install; end
        end
        allow(keg).to receive_messages(
          rack:       HOMEBREW_CELLAR/formula_name,
          linked?:    false,
          link:       1,
          name:       formula_name,
          to_formula: test_formula,
          to_s:       "#{formula_name}/1.0",
        )
        allow(Homebrew::Unlink).to receive(:unlink_link_overwrite_formulae)
      end

      it "does not print keg-only output when linking" do
        cmd = link_command(keg, keg_only: true)
        unexpected_output = /unexpected caveat output|unexpected post_install output|
                             To\sput\skeg-only\sfirst\sin\syour\sPATH|keg-only/x

        expect { cmd.run }.to not_to_output(unexpected_output).to_stdout.and not_to_output.to_stderr
      end
    end
  end
end
