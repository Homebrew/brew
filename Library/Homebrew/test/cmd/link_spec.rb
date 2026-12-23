# typed: true
# frozen_string_literal: true

require "cmd/link"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::Link do
  let(:cask) { Cask::CaskLoader.from_path(cask_path("with-binary")) }

  let(:cmd) { described_class.new(["--cask", "with-binary"]) }

  it_behaves_like "parseable arguments"

  def link_command(keg, keg_only:)
    cmd = described_class.new([keg.name])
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
