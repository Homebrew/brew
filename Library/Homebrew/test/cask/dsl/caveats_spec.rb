# typed: true
# frozen_string_literal: true

require "test/cask/dsl/shared_examples/base"

RSpec.describe Cask::DSL::Caveats, :cask do
  subject(:caveats) { described_class.new(cask) }

  let(:cask) { Cask::CaskLoader.from_path(cask_path("with-caveats-everything")) }

  before { Homebrew::SimulateSystem.os = :sonoma }

  it_behaves_like Cask::DSL::Base

  describe "#to_s" do
    let!(:expected_caveats_str) do
      <<~EOS
        Custom caveat text.

        You must log out and log back in for the installation of #{cask} to take effect.
      EOS
    end

    before do
      caveats.eval_caveats do
        T.bind(self, Cask::DSL::Caveats)
        logout
        "Custom caveat text."
      end
    end

    it "includes caveat text for methods and strings" do
      expect(caveats.to_s).to eq(expected_caveats_str)
    end
  end

  describe "#to_s_without_conditional" do
    context "with a conditional Rosetta caveat" do
      let!(:expected_caveats_str) do
        <<~EOS
          #{cask} is built for Intel macOS and so requires Rosetta 2 to be installed.
          You can install Rosetta 2 with:
            softwareupdate --install-rosetta --agree-to-license
          Note that it is very difficult to remove Rosetta 2 once it is installed.
        EOS
      end

      before do
        allow(Homebrew::SimulateSystem).to receive(:current_arch).and_return(:arm)
        allow(Hardware::CPU).to receive(:rosetta_installed?).and_return(false)
        caveats.eval_caveats do
          T.bind(self, Cask::DSL::Caveats)
          requires_rosetta
        end
      end

      it "excludes requires_rosetta caveat text" do
        expect(caveats).to have_attributes(to_s: eq(expected_caveats_str), to_s_without_conditional: be_empty)
      end
    end

    context "with non-conditional built-in caveats" do
      let!(:expected_caveats_str) do
        <<~EOS
          You must reboot for the installation of #{cask} to take effect.
        EOS
      end

      it "keeps the caveats" do
        caveats.eval_caveats do
          T.bind(self, Cask::DSL::Caveats)
          reboot
        end

        expect(caveats.to_s_without_conditional).to eq(expected_caveats_str)
      end
    end

    it "keeps custom caveats" do
      caveats.eval_caveats { "Custom caveat text\n" }

      expect(caveats.to_s_without_conditional).to eq("Custom caveat text\n")
    end
  end

  describe "#invoked?" do
    context "for invoked caveats" do
      before do
        allow(Homebrew::SimulateSystem).to receive(:current_arch).and_return(:arm)
        caveats.eval_caveats do
          T.bind(self, Cask::DSL::Caveats)
          requires_rosetta
        end
      end

      it "returns true" do
        expect(caveats.invoked?(:requires_rosetta)).to be true
      end
    end

    context "when caveat condition is false" do
      before do
        allow(Homebrew::SimulateSystem).to receive(:current_arch).and_return(:intel)
        caveats.eval_caveats do
          T.bind(self, Cask::DSL::Caveats)
          requires_rosetta
        end
      end

      it "returns true even" do
        expect([caveats.invoked?(:requires_rosetta), caveats.to_s]).to match([be(true), be_empty])
      end
    end

    it "returns false for non-invoked caveats" do
      expect(caveats.invoked?(:requires_rosetta)).to be false
    end
  end

  describe "#eval_caveats" do
    it "returns nil if the block does not return anything" do
      caveats.eval_caveats do
        # Intentionally empty to exercise the `return unless result` guard
      end

      expect(caveats.to_s).to be_empty
    end
  end

  describe "#kext" do
    context "for macOS Sonoma or later" do
      let(:expected_caveats_str) do
        <<~EOS
          #{cask} requires a kernel extension to work.
          If the installation fails, retry after you enable it in:
            System Settings → Privacy & Security

          For more information, refer to vendor documentation or this Apple Technical Note:
            https://developer.apple.com/library/content/technotes/tn2459/_index.html
        EOS
      end

      before do
        Homebrew::SimulateSystem.os = :sonoma
        expected_caveats_str

        caveats.eval_caveats do
          T.bind(self, Cask::DSL::Caveats)
          kext
        end
      end

      it "returns System Settings" do
        expect(caveats.to_s).to eq(expected_caveats_str)
      end
    end

    context "for Linux" do
      before do
        Homebrew::SimulateSystem.with(os: :linux) do
          caveats.eval_caveats do
            T.bind(self, Cask::DSL::Caveats)
            kext
          end
        end
      end

      it "omits the kext caveat" do
        expect(caveats.to_s).to be_empty
      end
    end

    context "for macOS Ventura and earlier" do
      before do
        Homebrew::SimulateSystem.os = :ventura
        caveats.eval_caveats do
          T.bind(self, Cask::DSL::Caveats)
          kext
        end
      end

      it "omits the kext caveat" do
        expect(caveats.to_s).to be_empty
      end
    end
  end

  describe "#unsigned_accessibility" do
    let(:expected_caveats_str) do
      <<~EOS
        #{cask} is not signed and requires Accessibility access. Enable it in:
          System Settings → Privacy & Security → Accessibility

        After each update, untick and retick #{cask}.app there to restore access.
      EOS
    end

    it "names the requested permission" do
      caveats.eval_caveats do
        T.bind(self, Cask::DSL::Caveats)
        unsigned_accessibility "Screen Recording"
      end

      expect(caveats.to_s).to include("requires Screen Recording access")
    end

    context "for macOS Ventura or later" do
      before do
        Homebrew::SimulateSystem.os = :ventura
        caveats.eval_caveats do
          T.bind(self, Cask::DSL::Caveats)
          unsigned_accessibility
        end
      end

      it "returns System Settings text" do
        expect(caveats.to_s).to eq(expected_caveats_str)
      end
    end

    context "for macOS Monterey and earlier" do
      let(:test_expected_caveats_str) do
        <<~EOS
          #{cask} is not signed and requires Accessibility access. Enable it in:
            System Preferences → Security & Privacy → Privacy → Accessibility

          After each update, untick and retick #{cask}.app there to restore access.
        EOS
      end

      before do
        Homebrew::SimulateSystem.os = :monterey
        test_expected_caveats_str

        caveats.eval_caveats do
          T.bind(self, Cask::DSL::Caveats)
          unsigned_accessibility
        end
      end

      it "returns System Preferences text" do
        expect(caveats.to_s).to eq(test_expected_caveats_str)
      end
    end

    context "when the argument is `nil`" do
      before do
        Homebrew::SimulateSystem.with(os: :ventura) do
          caveats.eval_caveats do
            T.bind(self, Cask::DSL::Caveats)
            unsigned_accessibility nil
          end
        end
      end

      it "returns text using default `access` value" do
        expect(caveats.to_s).to eq(expected_caveats_str)
      end
    end

    context "for Linux" do
      before do
        Homebrew::SimulateSystem.with(os: :linux) do
          caveats.eval_caveats do
            T.bind(self, Cask::DSL::Caveats)
            unsigned_accessibility
          end
        end
      end

      it "omits the unsigned_accessibility caveat" do
        expect(caveats.to_s).to be_empty
      end
    end
  end

  describe "#path_environment_variable" do
    let!(:expected_caveats_str) do
      <<~EOS
        To use #{cask}, you may need to add the /example/path directory
        to your PATH environment variable, e.g. (for Bash shell):
          export PATH=/example/path:"$PATH"
      EOS
    end

    it "returns PATH environment variable caveat text" do
      caveats.eval_caveats do
        T.bind(self, Cask::DSL::Caveats)
        path_environment_variable "/example/path"
      end

      expect(caveats.to_s).to eq(expected_caveats_str)
    end
  end

  describe "#zsh_path_helper" do
    let!(:expected_caveats_str) do
      <<~EOS
        To use #{cask}, zsh users may need to add the following line to their
        ~/.zprofile. (Among other effects, /example/path will be added to the
        PATH environment variable):
          eval `/usr/libexec/path_helper -s`
      EOS
    end

    it "returns Zsh PATH helper caveat text" do
      caveats.eval_caveats do
        T.bind(self, Cask::DSL::Caveats)
        zsh_path_helper "/example/path"
      end

      expect(caveats.to_s).to eq(expected_caveats_str)
    end
  end

  describe "#files_in_usr_local" do
    # Load the cask before `HOMEBREW_PREFIX` is stubbed with a `String`:
    # `Cask::Caskroom.path` needs a `Pathname`.
    before { cask }

    context "when HOMEBREW_PREFIX starts with /usr/local" do
      let(:expected_caveats_str) do
        <<~EOS
          Cask #{cask} installs files under /usr/local. The presence of such
          files can cause warnings when running `brew doctor`, which is considered
          to be a bug in Homebrew's cask handling.
        EOS
      end

      before do
        stub_const("HOMEBREW_PREFIX", "/usr/local")
        expected_caveats_str

        caveats.eval_caveats do
          T.bind(self, Cask::DSL::Caveats)
          files_in_usr_local
        end
      end

      it "returns files in /usr/local caveat text" do
        expect(caveats.to_s).to eq(expected_caveats_str)
      end
    end

    context "when HOMEBREW_PREFIX does not start /usr/local" do
      before do
        stub_const("HOMEBREW_PREFIX", "/opt/homebrew")
        caveats.eval_caveats do
          T.bind(self, Cask::DSL::Caveats)
          files_in_usr_local
        end
      end

      it "does not return caveat text" do
        expect(caveats.to_s).to be_empty
      end
    end
  end

  describe "#depends_on_java" do
    let(:expected_caveats_str) do
      <<~EOS
        #{cask} requires Java. You can install the latest version with:
          brew install --cask temurin
      EOS
    end

    let!(:test_expected_caveats_str) do
      <<~EOS
        #{cask} requires Java 11+. You can install the latest version with:
          brew install --cask temurin
      EOS
    end

    it "returns generic required Java caveat text without an argument" do
      caveats.eval_caveats do
        T.bind(self, Cask::DSL::Caveats)
        depends_on_java
      end

      expect(caveats.to_s).to eq(expected_caveats_str)
    end

    it "returns generic required Java caveat text for `:any` value" do
      caveats.eval_caveats do
        T.bind(self, Cask::DSL::Caveats)
        depends_on_java :any
      end

      expect(caveats.to_s).to eq(expected_caveats_str)
    end

    it "returns required Java caveat text with latest temurin for a version string including a plus sign" do
      caveats.eval_caveats do
        T.bind(self, Cask::DSL::Caveats)
        depends_on_java "11+"
      end

      expect(caveats.to_s).to eq(test_expected_caveats_str)
    end

    context "with versioned temurin for a version string not including a plus sign" do
      let!(:test_expected_caveats_str) do
        <<~EOS
          #{cask} requires Java 11. You can install it with:
            brew install --cask temurin@11
        EOS
      end

      it "returns required Java caveat text" do
        caveats.eval_caveats do
          T.bind(self, Cask::DSL::Caveats)
          depends_on_java "11"
        end

        expect(caveats.to_s).to eq(test_expected_caveats_str)
      end
    end
  end

  describe "#requires_rosetta" do
    context "if the current arch is :arm and Rosetta 2 is not installed" do
      let(:expected_caveats_str) do
        <<~EOS
          #{cask} is built for Intel macOS and so requires Rosetta 2 to be installed.
          You can install Rosetta 2 with:
            softwareupdate --install-rosetta --agree-to-license
          Note that it is very difficult to remove Rosetta 2 once it is installed.
        EOS
      end

      before do
        allow(Homebrew::SimulateSystem).to receive(:current_arch).and_return(:arm)
        allow(Hardware::CPU).to receive(:rosetta_installed?).and_return(false)
        expected_caveats_str

        caveats.eval_caveats do
          T.bind(self, Cask::DSL::Caveats)
          requires_rosetta
        end
      end

      it "returns Rosetta caveat text" do
        expect(caveats.to_s).to eq(expected_caveats_str)
      end
    end

    context "if the current arch is :arm but Rosetta 2 is already installed" do
      before do
        allow(Homebrew::SimulateSystem).to receive(:current_arch).and_return(:arm)
        allow(Hardware::CPU).to receive(:rosetta_installed?).and_return(true)
        caveats.eval_caveats do
          T.bind(self, Cask::DSL::Caveats)
          requires_rosetta
        end
      end

      it "does not return a caveat string" do
        expect(caveats.to_s).to be_empty
      end
    end

    context "if the current arch is not :arm" do
      before do
        allow(Homebrew::SimulateSystem).to receive(:current_arch).and_return(:intel)
        caveats.eval_caveats do
          T.bind(self, Cask::DSL::Caveats)
          requires_rosetta
        end
      end

      it "does not return a caveat string" do
        expect(caveats.to_s).to be_empty
      end
    end

    context "for Linux" do
      before do
        allow(Hardware::CPU).to receive(:rosetta_installed?).and_return(false)

        Homebrew::SimulateSystem.with(os: :linux, arch: :arm) do
          caveats.eval_caveats do
            T.bind(self, Cask::DSL::Caveats)
            requires_rosetta
          end
        end
      end

      it "does not return a caveat string" do
        expect(caveats.to_s).to be_empty
      end
    end
  end

  describe "#logout" do
    let!(:expected_caveats_str) do
      <<~EOS
        You must log out and log back in for the installation of #{cask} to take effect.
      EOS
    end

    it "returns log out caveat text" do
      caveats.eval_caveats do
        T.bind(self, Cask::DSL::Caveats)
        logout
      end

      expect(caveats.to_s).to eq(expected_caveats_str)
    end
  end

  describe "#reboot" do
    let!(:expected_caveats_str) do
      <<~EOS
        You must reboot for the installation of #{cask} to take effect.
      EOS
    end

    it "returns reboot caveat text" do
      caveats.eval_caveats do
        T.bind(self, Cask::DSL::Caveats)
        reboot
      end

      expect(caveats.to_s).to eq(expected_caveats_str)
    end
  end

  describe "#license" do
    let!(:expected_caveats_str) do
      <<~EOS
        Installing #{cask} means you have AGREED to the license at:
          https://brew.sh/test-license/
      EOS
    end

    it "returns license caveat text" do
      caveats.eval_caveats do
        T.bind(self, Cask::DSL::Caveats)
        license "https://brew.sh/test-license/"
      end

      expect(caveats.to_s).to eq(expected_caveats_str)
    end
  end

  describe "#free_license" do
    let!(:expected_caveats_str) do
      <<~EOS
        The vendor offers a free license for #{cask} at:
          https://brew.sh/test-free-license/
      EOS
    end

    it "returns license caveat text" do
      caveats.eval_caveats do
        T.bind(self, Cask::DSL::Caveats)
        free_license "https://brew.sh/test-free-license/"
      end

      expect(caveats.to_s).to eq(expected_caveats_str)
    end
  end
end
