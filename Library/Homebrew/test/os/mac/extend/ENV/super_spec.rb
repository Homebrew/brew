# typed: true
# frozen_string_literal: true

require "extend/ENV"
require "extend/ENV/super"

RSpec.describe OS::Mac::Superenv, :needs_macos do
  subject(:env) { {}.extend(EnvActivation).extend(Superenv) }

  # The build environment only keeps search paths that exist.
  let(:sdk_path) { mktmpdir }
  let(:xcode_prefix) { Pathname("/Applications/Xcode.app/Contents/Developer") }

  def sdk(source) = OS::Mac::SDK.new(MacOSVersion.new("14"), sdk_path, source)

  def installed_gcc(name)
    gcc = formula(name, url: "https://brew.sh/gcc-14.2.0.tar.gz")
    gcc.prefix.mkpath
    FileUtils.touch gcc.prefix/AbstractTab::FILENAME
    [gcc.opt_bin, gcc.opt_lib/"gcc/14"].each(&:mkpath)
    gcc
  end

  # Disabled methods keep working for a formula loaded from a keg, e.g. to test or reinstall it.
  def call_from_keg_formula(method)
    keg_formula = HOMEBREW_CELLAR/"foo/1.0/.brew/foo.rb"
    RubyVM::InstructionSequence.compile("->(env) { env.#{method} }", keg_formula.to_s).eval.call(env)
  end

  before do
    allow(MacOS).to receive_messages(version: MacOSVersion.new("14"), sdk: sdk(:clt),
                                     active_developer_dir: xcode_prefix.to_s)
    allow(MacOS::Xcode).to receive_messages(without_clt?: false, prefix: xcode_prefix)
    allow(DevelopmentTools).to receive(:clang_build_version).and_return(Version.new("1600"))
    allow(Homebrew::Diagnostic).to receive(:checks)
  end

  describe "#setup_build_environment" do
    it "uses Xcode as the developer directory for an Xcode SDK", :aggregate_failures do
      allow(MacOS).to receive(:sdk).and_return(sdk(:xcode))

      env.setup_build_environment

      expect(env["HOMEBREW_SDKROOT"]).to eq(sdk_path.to_s)
      expect(env["HOMEBREW_DEVELOPER_DIR"]).to eq(xcode_prefix.to_s)
    end

    it "uses GNU M4 when the active Command Line Tools do not provide m4" do
      allow(MacOS).to receive(:active_developer_dir).and_return(MacOS::CLT::PKG_PATH)
      allow(File).to receive(:exist?).and_call_original
      allow(File).to receive(:exist?).with("#{MacOS::CLT::PKG_PATH}/usr/bin/m4").and_return(false)
      allow(DevelopmentTools).to receive(:locate).and_call_original
      allow(DevelopmentTools).to receive(:locate).with("gm4").and_return(HOMEBREW_PREFIX/"bin/gm4")

      env.setup_build_environment

      expect(env["M4"]).to eq("#{HOMEBREW_PREFIX}/bin/gm4")
    end

    it "does not set M4 when the active Command Line Tools provide m4" do
      allow(MacOS).to receive(:active_developer_dir).and_return(MacOS::CLT::PKG_PATH)
      allow(File).to receive(:exist?).and_call_original
      allow(File).to receive(:exist?).with("#{MacOS::CLT::PKG_PATH}/usr/bin/m4").and_return(true)

      env.setup_build_environment

      expect(env["M4"]).to be_nil
    end

    it "searches the SDK's and Homebrew LLVM's libraries when building with Homebrew's Clang" do
      sdk_lib = sdk_path/"usr/lib"
      llvm_lib = HOMEBREW_PREFIX/"opt/llvm/lib"
      [sdk_lib, llvm_lib].each(&:mkpath)
      env["HOMEBREW_CC"] = "llvm_clang"

      env.setup_build_environment

      expect(env["HOMEBREW_LIBRARY_PATHS"].split(File::PATH_SEPARATOR)).to include(sdk_lib.to_s, llvm_lib.to_s)
    end

    it "does not search the SDK's libraries when building with Apple's Clang" do
      (sdk_path/"usr/lib").mkpath

      env.setup_build_environment

      expect(env["HOMEBREW_LIBRARY_PATHS"].to_s).not_to include("#{sdk_path}/usr/lib")
    end

    it "builds bottles for the requested CPU", :aggregate_failures do
      env.setup_build_environment(build_bottle: true, bottle_arch: "core2")
      expect(env["HOMEBREW_OPTFLAGS"]).to eq("-march=core2")

      env.setup_build_environment(build_bottle: true, bottle_arch: "custom_cpu")
      expect(env["HOMEBREW_OPTFLAGS"]).to eq("-march=custom_cpu")
    end

    it "prefers the newest Python dependency's unversioned executables" do
      pythons = [
        formula("python@3.12", url: "https://brew.sh/python-3.12.1.tar.gz"),
        formula("python@3.13", url: "https://brew.sh/python-3.13.1.tar.gz"),
      ]
      python_bins = pythons.map { |python| (python.opt_libexec/"bin").tap(&:mkpath).to_s }
      env.deps = pythons

      env.setup_build_environment

      expect(env["PATH"].split(File::PATH_SEPARATOR) & python_bins).to eq(python_bins.reverse)
    end

    it "adds keg-only dependencies' aclocal macros to ACLOCAL_PATH" do
      keg_only = formula("keg-only", url: "https://brew.sh/keg-only-1.0.tar.gz")
      aclocal = (keg_only.opt_share/"aclocal").tap(&:mkpath)
      env.keg_only_deps = [keg_only]

      env.setup_build_environment

      expect(env["ACLOCAL_PATH"]).to eq(aclocal.to_s)
    end

    context "with a formula" do
      let(:f) { formula("testball", url: "https://brew.sh/testball-1.0.tar.gz") }

      before { allow(MacOS).to receive(:sdk_for_formula).with(f).and_return(sdk(:clt)) }

      it "makes archives deterministic and trusts the system iconv", :aggregate_failures do
        env.setup_build_environment(formula: f)

        expect(env["ZERO_AR_DATE"]).to eq("1")
        expect(env["am_cv_func_iconv_works"]).to eq("yes")
      end

      it "does not trust the system iconv before macOS Sonoma" do
        allow(MacOS).to receive(:version).and_return(MacOSVersion.new("13"))

        env.setup_build_environment(formula: f)

        expect(env["am_cv_func_iconv_works"]).to be_nil
      end

      it "stops build tools from downloading or bundling their own dependencies" do
        env.setup_build_environment(formula: f)

        expect(env).to include(
          "HOMEBREW_FORMULA_PREFIX"    => f.prefix.to_s,
          "OPENSSL_NO_VENDOR"          => "1",
          "GOTOOLCHAIN"                => "local",
          "MATURIN_NO_INSTALL_RUST"    => "1",
          "HIDAPI_SYSTEM_HIDAPI"       => "1",
          "PYZMQ_NO_BUNDLE"            => "1",
          "SODIUM_INSTALL"             => "system",
          "BUNDLE_FORCE_RUBY_PLATFORM" => "true",
          "BUNDLE_VERSION"             => "system",
          "BUNDLE_WITHOUT"             => "development:test",
          "OPAMNODEPEXTS"              => "1",
          "OPAMYES"                    => "1",
        )
      end
    end

    context "when building with Homebrew GCC", :no_api do
      it "adds the versioned GCC formula's tools and runtime libraries", :aggregate_failures do
        stub_formula_loader(formula("gcc", url: "https://brew.sh/gcc-15.1.0.tar.gz"))
        gcc = installed_gcc("gcc@14")
        stub_formula_loader(gcc)
        env["HOMEBREW_CC"] = "gcc-14"

        env.setup_build_environment

        expect(env["PATH"].split(File::PATH_SEPARATOR).last).to eq(gcc.opt_bin.to_s)
        expect(env["HOMEBREW_LIBRARY_PATHS"].split(File::PATH_SEPARATOR).first).to eq("#{gcc.opt_lib}/gcc/14")
      end

      it "keeps a previously chosen GCC whose formula is unavailable out of the search paths", :aggregate_failures do
        env.public_send(:"gcc-14")

        env.setup_build_environment

        expect(env["HOMEBREW_CC"]).to eq("gcc-14")
        expect(env["PATH"]).not_to include("gcc")
        expect(env["HOMEBREW_LIBRARY_PATHS"].to_s).not_to include("gcc")
      end
    end
  end

  describe "#no_weak_imports" do
    it "is disabled" do
      expect { env.no_weak_imports }.to raise_error(MethodDeprecatedError, /ENV\.no_weak_imports is disabled/)
    end

    it "still tells the compiler shim to reject weak imports for a formula loaded from a keg" do
      call_from_keg_formula(:no_weak_imports)

      expect(env["HOMEBREW_CCCFG"]).to eq("w")
    end
  end

  describe "#no_fixup_chains" do
    it "is disabled" do
      expect { env.no_fixup_chains }.to raise_error(MethodDeprecatedError, /ENV\.no_fixup_chains is disabled/)
    end

    it "still tells the compiler shim not to use chained fixups for a formula loaded from a keg" do
      allow(DevelopmentTools).to receive(:ld64_version).and_return(Version.new("711"))

      call_from_keg_formula(:no_fixup_chains)

      expect(env["HOMEBREW_CCCFG"]).to eq("f")
    end
  end
end
