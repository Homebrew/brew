# typed: true
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "cmd/tap-info"

RSpec.describe Homebrew::Cmd::TapInfo do
  it_behaves_like "parseable arguments"

  it "gets information for a given Tap", :integration_test do
    setup_test_tap

    # Run without the Sorbet runtime so this exercises the same `require` graph as
    # a real `brew tap-info`, which loads fewer files.
    brew_env = {
      "HOMEBREW_SORBET_RUNTIME"   => nil,
      "HOMEBREW_SORBET_RECURSIVE" => nil,
      "HOMEBREW_NO_GITHUB_API"    => "1",
    }

    expect { brew "tap-info", "--json=v1", "--installed", brew_env }
      .to output(%r{https://github\.com/Homebrew/homebrew-foo}).to_stdout
      .and not_to_output.to_stderr.and be_a_success
  end

  context "with `--installed` when the core taps are not tapped locally" do
    let(:tap) { instance_double(Tap, to_s: "thirdparty/foo") }

    before do
      # Using the API means `Tap.each` also yields `homebrew/core` and `homebrew/cask`.
      allow(Homebrew::EnvConfig).to receive(:no_install_from_api?).and_return(false)
      allow(Tap).to receive(:installed).and_return([tap])
    end

    it "only prints information for installed taps" do
      tap_info = described_class.new(["--installed"])
      expect(tap_info).to receive(:print_tap_info).with([tap])

      tap_info.run
    end

    it "only prints JSON for installed taps" do
      tap_info = described_class.new(["--installed", "--json"])
      expect(tap_info).to receive(:print_tap_json).with([tap])

      tap_info.run
    end
  end

  it "display brief statistics for all installed taps" do
    tap = instance_double(Tap, formula_files: [], command_files: [], private?: false)
    allow(Tap).to receive(:installed).and_return([tap])

    expect { described_class.new([]).run }
      .to output(/\d+ taps?, \d+ private/).to_stdout
      .and not_to_output.to_stderr
  end

  context "when tap trust is required" do
    let!(:test_tap) do
      require "trust"

      tap_path = mktmpdir/"thirdparty/foo"
      tap_path.mkpath
      instance_double(
        Tap,
        to_s:            "thirdparty/foo",
        installed?:      true,
        contents:        [],
        private?:        false,
        path:            tap_path,
        remote:          "https://github.com/thirdparty/homebrew-foo",
        default_remote:  "https://github.com/thirdparty/homebrew-foo",
        git_head:        "abc123",
        git_last_commit: "1 second ago",
        git_branch:      "main",
      )
    end

    test_each([[true, "Trusted"], [false, "Untrusted"]]) do |trusted, status|
      it "prints #{status.downcase} tap status" do
        tap_info = described_class.new([])
        allow(tap_info).to receive(:print_tap_listings).with(test_tap)
        allow(Homebrew::Trust).to receive(:trusted_tap?).with(test_tap).and_return(trusted)

        expect { tap_info.print_tap_info([test_tap]) }
          .to output(%r{thirdparty/foo: Installed\n#{status}\nNo commands/casks/formulae}).to_stdout
      end
    end
  end

  context "with a tap containing casks" do
    before do
      tap_path = setup_test_tap
      (tap_path/"Casks").mkpath
      (tap_path/"Casks/foo-cask.rb").write <<~RUBY
        cask "foo-cask" do
          version "1.0"
          sha256 :no_check

          url "https://brew.sh/foo-cask-\#{version}.dmg"
          name "Foo Cask"
          homepage "https://brew.sh"

          app "Foo.app"
        end
      RUBY
    end

    it "lists the casks", :integration_test do
      # Run without the Sorbet runtime so this exercises the same `require` graph as
      # a real `brew tap-info`, which loads fewer files.
      brew_env = {
        "HOMEBREW_SORBET_RUNTIME"   => nil,
        "HOMEBREW_SORBET_RECURSIVE" => nil,
        "HOMEBREW_NO_GITHUB_API"    => "1",
      }

      expect { brew "tap-info", "homebrew/foo", brew_env }
        .to output(/==> Casks\nfoo-cask\n/).to_stdout
        .and not_to_output.to_stderr.and be_a_success
    end
  end

  describe "#print_tap_json" do
    it "prints tap hashes as JSON in the given order" do
      taps = [
        instance_double(Tap, to_hash: { "name" => "user/a" }),
        instance_double(Tap, to_hash: { "name" => "user/b" }),
      ]

      expect { described_class.new([]).print_tap_json(taps) }
        .to output(%r{"name":\s*"user/a".*"name":\s*"user/b"}m).to_stdout
    end
  end

  describe "#decorate_formula" do
    let(:tap_info) { described_class.new([]) }
    let(:tap) { instance_double(Tap, name: "homebrew/foo") }

    before do
      allow($stdout).to receive(:tty?).and_return(true)
      allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)
    end

    it "does not mark an uninstalled formula" do
      expect(tap_info.decorate_formula(tap, "missing", installed: false)).not_to include("✘")
    end

    it "falls back to the plain name when the formula is unavailable" do
      allow(Formulary).to receive(:factory).with("homebrew/foo/gone")
                                           .and_raise(FormulaUnavailableError, "homebrew/foo/gone")

      expect(tap_info.decorate_formula(tap, "gone", installed: true)).to match(/gone.*✔/)
    end

    it "falls back to the plain name when the formula is in an untrusted tap" do
      allow(Formulary).to receive(:factory).with("homebrew/foo/untrusted")
                                           .and_raise(Homebrew::UntrustedTapError, "untrusted")

      expect(tap_info.decorate_formula(tap, "untrusted", installed: true)).to match(/untrusted.*✔/)
    end

    it "does not hide unexpected errors" do
      allow(Formulary).to receive(:factory).with("homebrew/foo/broken").and_raise(NoMethodError, "broken")

      expect { tap_info.decorate_formula(tap, "broken", installed: true) }.to raise_error(NoMethodError, "broken")
    end

    context "with an installed formula" do
      before do
        formula = instance_double(
          Formula,
          outdated?:       false,
          deprecated?:     false,
          disabled?:       false,
          incompatible?:   false,
          valid_platform?: true,
        )
        allow(Formulary).to receive(:factory).with("homebrew/foo/installed").and_return(formula)
      end

      it "marks it as satisfied" do
        expect(tap_info.decorate_formula(tap, "installed", installed: true)).to match(/installed.*✔/)
      end
    end

    context "with an outdated installed formula" do
      before do
        formula = instance_double(
          Formula,
          outdated?:       true,
          deprecated?:     false,
          disabled?:       false,
          incompatible?:   false,
          valid_platform?: true,
        )
        allow(Formulary).to receive(:factory).with("homebrew/foo/outdated").and_return(formula)
      end

      it "marks it as upgradable" do
        expect(tap_info.decorate_formula(tap, "outdated", installed: true)).to match(/outdated.*↑/)
      end
    end

    context "with `(deprecated)`" do
      before do
        formula = instance_double(
          Formula,
          outdated?:       false,
          deprecated?:     true,
          disabled?:       false,
          incompatible?:   false,
          valid_platform?: true,
        )
        allow(Formulary).to receive(:factory).with("homebrew/foo/old").and_return(formula)
      end

      it "marks a deprecated formula" do
        expect(tap_info.decorate_formula(tap, "old", installed: false)).to match(/old.*\(deprecated\)/)
      end
    end

    context "with `(disabled)` and ⊘" do
      before do
        formula = instance_double(
          Formula,
          outdated?:       false,
          deprecated?:     false,
          disabled?:       true,
          incompatible?:   false,
          valid_platform?: true,
        )
        allow(Formulary).to receive(:factory).with("homebrew/foo/gone").and_return(formula)
      end

      it "marks a disabled formula" do
        expect(tap_info.decorate_formula(tap, "gone", installed: false)).to match(/gone.*⊘.*\(disabled\)/)
      end
    end

    context "with `(incompatible)` and ⊘" do
      before do
        formula = instance_double(
          Formula,
          outdated?:       false,
          deprecated?:     false,
          disabled?:       false,
          incompatible?:   true,
          valid_platform?: true,
        )
        allow(Formulary).to receive(:factory).with("homebrew/foo/newer").and_return(formula)
      end

      it "marks an incompatible formula" do
        expect(tap_info.decorate_formula(tap, "newer", installed: false)).to match(/newer.*⊘.*\(incompatible\)/)
      end
    end

    context "with a formula that cannot be installed on this platform" do
      before do
        formula = instance_double(
          Formula,
          outdated?:       false,
          deprecated?:     false,
          disabled?:       false,
          incompatible?:   false,
          valid_platform?: false,
        )
        allow(Formulary).to receive(:factory).with("homebrew/foo/incompatible").and_return(formula)
      end

      it "marks it with ⊘" do
        expect(tap_info.decorate_formula(tap, "incompatible", installed: false)).to match(/incompatible.*⊘/)
      end
    end
  end

  describe "#decorate_cask" do
    let(:tap_info) { described_class.new([]) }
    let(:tap) { instance_double(Tap, name: "homebrew/foo") }

    before do
      allow($stdout).to receive(:tty?).and_return(true)
      allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)
    end

    it "does not mark an uninstalled cask" do
      expect(tap_info.decorate_cask(tap, "missing", installed: false)).not_to include("✘")
    end

    it "falls back to the plain token when the cask is unavailable" do
      allow(Cask::CaskLoader).to receive(:load).with("homebrew/foo/gone")
                                               .and_raise(Cask::CaskUnavailableError.new("gone", "not found"))

      expect(tap_info.decorate_cask(tap, "gone", installed: true)).to match(/gone.*✔/)
    end

    it "falls back to the plain token when the cask is in an untrusted tap" do
      allow(Cask::CaskLoader).to receive(:load).with("homebrew/foo/untrusted")
                                               .and_raise(Homebrew::UntrustedTapError, "untrusted")

      expect(tap_info.decorate_cask(tap, "untrusted", installed: true)).to match(/untrusted.*✔/)
    end

    it "does not hide unexpected errors" do
      allow(Cask::CaskLoader).to receive(:load).with("homebrew/foo/broken").and_raise(NoMethodError, "broken")

      expect { tap_info.decorate_cask(tap, "broken", installed: true) }.to raise_error(NoMethodError, "broken")
    end

    context "with an installed cask" do
      before do
        cask = instance_double(
          Cask::Cask,
          outdated?:       false,
          deprecated?:     false,
          disabled?:       false,
          incompatible?:   false,
          valid_platform?: true,
        )
        allow(Cask::CaskLoader).to receive(:load).with("homebrew/foo/installed").and_return(cask)
      end

      it "marks it as satisfied" do
        expect(tap_info.decorate_cask(tap, "installed", installed: true)).to match(/installed.*✔/)
      end
    end

    context "with an outdated installed cask" do
      before do
        cask = instance_double(
          Cask::Cask,
          outdated?:       true,
          deprecated?:     false,
          disabled?:       false,
          incompatible?:   false,
          valid_platform?: true,
        )
        allow(Cask::CaskLoader).to receive(:load).with("homebrew/foo/outdated").and_return(cask)
      end

      it "marks it as upgradable" do
        expect(tap_info.decorate_cask(tap, "outdated", installed: true)).to match(/outdated.*↑/)
      end
    end

    context "with `(deprecated)`" do
      before do
        cask = instance_double(
          Cask::Cask,
          outdated?:       false,
          deprecated?:     true,
          disabled?:       false,
          incompatible?:   false,
          valid_platform?: true,
        )
        allow(Cask::CaskLoader).to receive(:load).with("homebrew/foo/old").and_return(cask)
      end

      it "marks a deprecated cask" do
        expect(tap_info.decorate_cask(tap, "old", installed: false)).to match(/old.*\(deprecated\)/)
      end
    end

    context "with `(disabled)` and ⊘" do
      before do
        cask = instance_double(
          Cask::Cask,
          outdated?:       false,
          deprecated?:     false,
          disabled?:       true,
          incompatible?:   false,
          valid_platform?: true,
        )
        allow(Cask::CaskLoader).to receive(:load).with("homebrew/foo/gone").and_return(cask)
      end

      it "marks a disabled cask" do
        expect(tap_info.decorate_cask(tap, "gone", installed: false)).to match(/gone.*⊘.*\(disabled\)/)
      end
    end

    context "with `(incompatible)` and ⊘" do
      before do
        cask = instance_double(
          Cask::Cask,
          outdated?:       false,
          deprecated?:     false,
          disabled?:       false,
          incompatible?:   true,
          valid_platform?: true,
        )
        allow(Cask::CaskLoader).to receive(:load).with("homebrew/foo/newer").and_return(cask)
      end

      it "marks an incompatible cask" do
        expect(tap_info.decorate_cask(tap, "newer", installed: false)).to match(/newer.*⊘.*\(incompatible\)/)
      end
    end

    context "with a cask that cannot be installed on this platform" do
      before do
        cask = instance_double(
          Cask::Cask,
          outdated?:       false,
          deprecated?:     false,
          disabled?:       false,
          incompatible?:   false,
          valid_platform?: false,
        )
        allow(Cask::CaskLoader).to receive(:load).with("homebrew/foo/incompatible").and_return(cask)
      end

      it "marks it with ⊘" do
        expect(tap_info.decorate_cask(tap, "incompatible", installed: false)).to match(/incompatible.*⊘/)
      end
    end
  end

  describe "#print_tap_listings" do
    let(:tap_info) { described_class.new([]) }

    before do
      allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)
    end

    context "with a small tap and a mix of installed and uninstalled entries" do
      let(:tap) do
        instance_double(
          Tap,
          name:          "homebrew/foo",
          remote:        "https://github.com/homebrew/homebrew-foo",
          command_files: [Pathname("/some/tap/cmd/brew-mycmd.rb")],
          formula_names: ["homebrew/foo/foo", "homebrew/foo/uninstalled-formula"],
          cask_tokens:   ["homebrew/foo/bar", "homebrew/foo/uninstalled-cask"],
        )
      end

      before do
        allow(Formula).to receive(:installed_formula_names).and_return(["foo"])
        allow(Cask::Caskroom).to receive(:tokens).and_return(["bar"])
        formula = instance_double(
          Formula,
          outdated?:       false,
          deprecated?:     false,
          disabled?:       false,
          incompatible?:   false,
          valid_platform?: true,
        )
        cask = instance_double(
          Cask::Cask,
          outdated?:       false,
          deprecated?:     false,
          disabled?:       false,
          incompatible?:   false,
          valid_platform?: true,
        )
        allow(Formulary).to receive(:factory).with("homebrew/foo/foo").and_return(formula)
        allow(Formulary).to receive(:factory).with("homebrew/foo/uninstalled-formula").and_return(formula)
        allow(Cask::CaskLoader).to receive(:load).with("homebrew/foo/bar").and_return(cask)
        allow(Cask::CaskLoader).to receive(:load).with("homebrew/foo/uninstalled-cask").and_return(cask)
      end

      it "lists every formula and cask, marking only the installed ones", :aggregate_failures do
        expect { tap_info.print_tap_listings(tap) }
          .to output(
            /Commands.*mycmd.*==> Formulae.*foo.*✔.*uninstalled-formula.*==> Casks.*bar.*✔.*uninstalled-cask/m,
          ).to_stdout
        expect { tap_info.print_tap_listings(tap) }.not_to output(/✘/).to_stdout
      end
    end

    context "with a large tap and some installed entries" do
      let(:formula_names) { (1..40).map { |i| "homebrew/foo/formula#{i}" } }
      let(:tap) do
        instance_double(
          Tap,
          name:          "homebrew/foo",
          remote:        "https://github.com/homebrew/homebrew-foo",
          command_files: [],
          formula_names: formula_names,
          cask_tokens:   [],
        )
      end

      before do
        allow(Formula).to receive(:installed_formula_names).and_return(["formula7"])
        allow(Cask::Caskroom).to receive(:tokens).and_return([])
        formula7 = instance_double(
          Formula,
          outdated?:       false,
          deprecated?:     false,
          disabled?:       false,
          incompatible?:   false,
          valid_platform?: true,
        )
        allow(Formulary).to receive(:factory).with("homebrew/foo/formula7").and_return(formula7)
      end

      it "warns about truncation and shows only installed entries under the standard header" do
        expect { tap_info.print_tap_listings(tap) }
          .to output(/==> Formulae.*formula7.*✔/m).to_stdout
          .and output(/Tap has more than 30 formulae; showing only installed entries\./).to_stderr
      end
    end

    context "with a small tap and nothing installed" do
      let(:tap) do
        instance_double(
          Tap,
          name:          "homebrew/foo",
          remote:        "https://github.com/homebrew/homebrew-foo",
          command_files: [],
          formula_names: ["homebrew/foo/foo", "homebrew/foo/baz"],
          cask_tokens:   ["homebrew/foo/bar"],
        )
      end

      before do
        allow(Formula).to receive(:installed_formula_names).and_return([])
        allow(Cask::Caskroom).to receive(:tokens).and_return([])
      end

      it "lists every formula and cask without uninstalled markers", :aggregate_failures do
        expect { tap_info.print_tap_listings(tap) }
          .to output(/==> Formulae.*baz.*foo.*==> Casks.*bar/m).to_stdout
        expect { tap_info.print_tap_listings(tap) }.not_to output(/✘/).to_stdout
      end
    end

    context "with a large tap and nothing installed" do
      let(:formula_names) { (1..40).map { |i| "homebrew/foo/formula#{i}" } }
      let(:tap) do
        instance_double(
          Tap,
          name:          "homebrew/foo",
          remote:        "https://github.com/homebrew/homebrew-foo",
          command_files: [],
          formula_names: formula_names,
          cask_tokens:   [],
        )
      end

      before do
        allow(Formula).to receive(:installed_formula_names).and_return([])
        allow(Cask::Caskroom).to receive(:tokens).and_return([])
      end

      it "shows a link to the tap remote and warns when nothing is installed" do
        expect { tap_info.print_tap_listings(tap) }
          .to output(%r{See: https://github.com/homebrew/homebrew-foo}).to_stdout
          .and output(/Tap has more than 30 formulae and none are installed\./).to_stderr
      end

      it "does not list individual formula names" do
        expect { tap_info.print_tap_listings(tap) }
          .not_to output(/formula1\b/).to_stdout
      end
    end
  end
end
