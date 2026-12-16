# typed: strict
# frozen_string_literal: true

require "cmd/missing"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::Missing do
  sig { returns(Cask::Cask) }
  subject(:cask) do
    instance_double(Cask::Cask, full_name: "with-depends-on-everything", to_s: "with-depends-on-everything")
  end

  sig { returns(Cask::Tab) }
  let(:tab) do
    instance_double(Cask::Tab, runtime_dependencies: {
      "cask"    => [{ "full_name" => "local-caffeine" }],
      "formula" => [{ "full_name" => "unar" }],
    })
  end

  it_behaves_like "parseable arguments"

  context "with a missing formula dependency" do
    before do
      setup_test_formula "foo"
      setup_test_formula "bar"

      (HOMEBREW_CELLAR/"bar/1.0").mkpath
      (HOMEBREW_CELLAR/"bar/1.0/INSTALL_RECEIPT.json").write(
        JSON.generate({
          "homebrew_version"     => "1.1.6",
          "runtime_dependencies" => [{ "full_name" => "foo", "version" => "1.0" }],
        }),
      )
    end

    sig { params(stdout: T.any(String, Regexp), missing: String, token: T.nilable(String)).void }
    def expect_missing(stdout, missing, token: nil)
      expect { brew "missing", *Array(token) }
        .to output(stdout).to_stdout.and be_a_failure.and output(<<~EOS).to_stderr
          Warning: You should `brew install` the missing dependencies:
            brew install --as-dependency #{missing}
        EOS
    end

    sig { returns(Cask::Cask) }
    let(:installed_cask) { Cask::CaskLoader.load("with-depends-on-everything") }

    it "prints missing Formula and Cask dependencies", :aggregate_failures, :cask, :integration_test, :no_api do
      expect_missing("foo\n", "foo")
      setup_test_formula "unar"
      InstallHelper.stub_cask_installation(installed_cask)
      expect_missing(/local-caffeine.*unar/, "local-caffeine local-transmission-zip unar with-depends-on-cask",
                     token: installed_cask.token)
    end
  end

  context "with missing cask dependencies" do
    before do
      HOMEBREW_CELLAR.mkpath
      allow(Formula).to receive(:installed).and_return([])
      allow(Cask::Caskroom).to receive(:casks).and_return([cask])
      allow(Cask::Tab).to receive(:for_cask).with(cask).and_return(tab)
    end

    it "prints the missing dependencies", :aggregate_failures, :cask, :no_api do
      expect { described_class.new([]).run }
        .to output("local-caffeine unar\n").to_stdout
        .and output(<<~EOS).to_stderr
          Warning: You should `brew install` the missing dependencies:
            brew install --as-dependency local-caffeine unar
        EOS

      expect(Homebrew).to have_failed
    end
  end

  context "for named casks" do
    sig { returns(Homebrew::Cmd::Missing) }
    let!(:cmd) { described_class.new(["with-depends-on-everything"]) }

    before do
      HOMEBREW_CELLAR.mkpath
      allow(cmd.args.named).to receive(:to_resolved_formulae_to_casks).and_return([[], [cask]].map(&:freeze).freeze)
      allow(Cask::Tab).to receive(:for_cask).with(cask).and_return(tab)
    end

    it "prints missing cask dependencies", :aggregate_failures, :cask, :no_api do
      expect { cmd.run }
        .to output("local-caffeine unar\n").to_stdout
        .and output(<<~EOS).to_stderr
          Warning: You should `brew install` the missing dependencies:
            brew install --as-dependency local-caffeine unar
        EOS

      expect(Homebrew).to have_failed
    end
  end

  it "prints no recovery instructions when no dependencies are missing" do
    HOMEBREW_CELLAR.mkpath
    allow(Formula).to receive(:installed).and_return([])
    allow(Cask::Caskroom).to receive(:casks).and_return([])

    expect { described_class.new([]).run }
      .to output("").to_stdout.and output("").to_stderr
  end

  context "when hiding dependencies" do
    before do
      HOMEBREW_CELLAR.mkpath
      allow(Formula).to receive(:installed).and_return([
        instance_double(Formula, full_name: "needs-foo", to_s: "needs-foo",
                                 missing_dependencies: [instance_double(Dependency, to_s: "foo")]),
      ])
      allow(Cask::Caskroom).to receive(:casks).and_return([])
    end

    it "prints no recovery instructions" do
      expect { described_class.new(["--hide=foo"]).run }
        .to output("foo\n").to_stdout
        .and output("").to_stderr
    end
  end
end
