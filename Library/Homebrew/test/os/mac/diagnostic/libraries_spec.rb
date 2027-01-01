# typed: true
# frozen_string_literal: true

require "diagnostic"

RSpec.describe OS::Mac::Diagnostic::Checks, :needs_macos do
  subject(:checks) { Homebrew::Diagnostic::Checks.new }

  before do
    # The checks also search the real `/usr/local`.
    allow(File).to receive(:exist?).and_call_original
    allow(File).to receive(:exist?).with(a_string_starting_with("/usr/local/")).and_return(false)
  end

  describe "#check_for_non_prefixed_findutils" do
    context "when findutils is installed" do
      let(:gnubin) { HOMEBREW_PREFIX/"opt/findutils/libexec/gnubin" }

      before do
        findutils = instance_double(Formula, any_version_installed?: true, opt_libexec: gnubin.parent,
                                             libexec: HOMEBREW_CELLAR/"findutils/1.0/libexec")
        allow(Formula).to receive(:[]).with("findutils").and_return(findutils)
        allow(Tab).to receive(:for_name).with("findutils").and_return(instance_double(Tab, with?: false))
        stub_const("ORIGINAL_PATHS", [HOMEBREW_PREFIX/"bin"])
      end

      it "reports the non-prefixed tools in PATH" do
        stub_const("ORIGINAL_PATHS", [gnubin, HOMEBREW_PREFIX/"bin"])

        expect(checks.check_for_non_prefixed_findutils&.text)
          .to eq("Putting non-prefixed findutils in your path can cause python builds to fail.\n")
      end

      it "reports an installation with default names" do
        allow(Tab).to receive(:for_name).with("findutils").and_return(instance_double(Tab, with?: true))

        expect(checks.check_for_non_prefixed_findutils&.text)
          .to eq("Putting non-prefixed findutils in your path can cause python builds to fail.\n")
      end

      it "accepts prefixed tools" do
        expect(checks.check_for_non_prefixed_findutils).to be_nil
      end
    end

    it "accepts an unavailable findutils formula", :no_api do
      expect(checks.check_for_non_prefixed_findutils).to be_nil
    end
  end

  describe "#check_for_gettext" do
    let(:libintl) { HOMEBREW_PREFIX/"lib/libintl.dylib" }

    before { libintl.dirname.mkpath }

    context "when gettext is linked" do
      before do
        stub_formula_loader formula("gettext", url: "gettext-1.0")
        (HOMEBREW_LINKED_KEGS/"gettext").mkpath
      end

      it "accepts files from the gettext keg" do
        keg_libintl = HOMEBREW_CELLAR/"gettext/1.0/lib/libintl.dylib"
        keg_libintl.dirname.mkpath
        FileUtils.touch keg_libintl
        libintl.make_symlink(keg_libintl)

        expect(checks.check_for_gettext).to be_nil
      end

      it "accepts files from the gettext keg of the ARM default prefix on Apple silicon" do
        arm_prefix = mktmpdir
        stub_const("HOMEBREW_MACOS_ARM_DEFAULT_PREFIX", arm_prefix.to_s)
        allow(Hardware::CPU).to receive(:physical_cpu_arm64?).and_return(true)
        keg_libintl = arm_prefix/"Cellar/gettext/1.0/lib/libintl.dylib"
        keg_libintl.dirname.mkpath
        FileUtils.touch keg_libintl
        libintl.make_symlink(keg_libintl)

        expect(checks.check_for_gettext).to be_nil
      end

      it "reports files from outside the gettext keg" do
        FileUtils.touch libintl

        expect(checks.check_for_gettext).to have_attributes(
          text:        start_with("gettext files detected at a system prefix."),
          remediation: have_attributes(text: "Consider removing these files:\n  #{libintl}\n"),
        )
      end
    end

    it "reports files when the gettext formula is unavailable", :no_api do
      FileUtils.touch libintl

      expect(checks.check_for_gettext&.remediation&.text).to eq("Consider removing these files:\n  #{libintl}\n")
    end
  end

  describe "#check_for_iconv" do
    let(:iconv_header) { HOMEBREW_PREFIX/"include/iconv.h" }

    before do
      iconv_header.dirname.mkpath
      FileUtils.touch iconv_header
    end

    context "when libiconv is linked" do
      before { (HOMEBREW_LINKED_KEGS/"libiconv").mkpath }

      it "suggests unlinking a libiconv formula that is not keg-only" do
        stub_formula_loader formula("libiconv", url: "libiconv-1.0")

        expect(checks.check_for_iconv).to have_attributes(
          text:        start_with("The linked `libiconv` formula conflicts with macOS's `libiconv`"),
          remediation: have_attributes(commands: ["brew unlink libiconv"]),
        )
      end

      it "accepts a keg-only libiconv formula" do
        libiconv = formula("libiconv", url: "libiconv-1.0") do
          T.bind(self, T.class_of(Formula))
          keg_only "it conflicts with macOS"
        end
        stub_formula_loader libiconv

        expect(checks.check_for_iconv).to be_nil
      end
    end

    it "reports files when the libiconv formula is unavailable", :no_api do
      expect(checks.check_for_iconv).to have_attributes(
        text:        start_with("libiconv files detected at a system prefix other than /usr."),
        remediation: have_attributes(text: "Consider removing these files:\n  #{iconv_header}\n"),
      )
    end
  end
end
