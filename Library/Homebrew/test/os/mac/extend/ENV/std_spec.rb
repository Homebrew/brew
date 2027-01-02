# typed: true
# frozen_string_literal: true

require "extend/ENV"
require "extend/ENV/std"

RSpec.describe OS::Mac::Stdenv, :needs_macos do
  subject(:env) { {}.extend(EnvActivation).extend(Stdenv) }

  let(:sdk_path) { "/Library/Developer/CommandLineTools/SDKs/MacOSX14.sdk" }

  # Disabled methods keep working for a formula loaded from a keg, e.g. to test or reinstall it.
  def call_from_keg_formula(method)
    keg_formula = HOMEBREW_CELLAR/"foo/1.0/.brew/foo.rb"
    RubyVM::InstructionSequence.compile("->(env) { env.#{method} }", keg_formula.to_s).eval.call(env)
  end

  before do
    sdk = OS::Mac::SDK.new(MacOSVersion.new("14"), sdk_path, :clt)
    allow(MacOS).to receive_messages(version: MacOSVersion.new("14"), sdk:, sdk_for_formula: sdk,
                                     sdk_path: Pathname(sdk_path))
    allow(MacOS::Xcode).to receive(:without_clt?).and_return(false)
    allow(DevelopmentTools).to receive_messages(clang_build_version: Version.new("1600"),
                                                llvm_clang_version:  Version::NULL,
                                                gcc_version:         Version::NULL)
    allow(Homebrew::Diagnostic).to receive(:checks)
  end

  describe "#setup_build_environment" do
    it "points the compiler and linker at the macOS SDK", :aggregate_failures do
      env.setup_build_environment

      expect(env["SDKROOT"]).to eq(sdk_path)
      expect(env["CFLAGS"]).to include("-mmacosx-version-min=14", "-isysroot#{sdk_path}")
      expect(env["CPPFLAGS"]).to end_with("-isysroot#{sdk_path}")
      expect(env["LDFLAGS"]).to start_with("-L#{HOMEBREW_PREFIX}/lib")
        .and include("-Wl,-headerpad_max_install_names").and end_with("-isysroot#{sdk_path}")
    end

    it "adds the SDK to the header and CMake search paths", :aggregate_failures do
      env.setup_build_environment

      expect(env["CPATH"]).to eq("#{HOMEBREW_PREFIX}/include:#{sdk_path}/usr/include")
      expect(env["CMAKE_PREFIX_PATH"]).to eq("#{HOMEBREW_PREFIX}:#{sdk_path}/usr")
      expect(env["CMAKE_FRAMEWORK_PATH"]).to eq("#{sdk_path}/System/Library/Frameworks")
    end

    it "searches Homebrew's pkg-config files for the macOS version" do
      stub_const("HOMEBREW_LIBRARY", HOMEBREW_LIBRARY_PATH.parent)

      env.setup_build_environment

      expect(env["PKG_CONFIG_LIBDIR"].split(File::PATH_SEPARATOR))
        .to include("#{HOMEBREW_LIBRARY_PATH}/os/mac/pkgconfig/14")
    end

    it "replaces the locale with a C character type", :aggregate_failures do
      env["LC_ALL"] = "en_GB.UTF-8"

      env.setup_build_environment

      expect(env["LC_ALL"]).to be_nil
      expect(env["LC_CTYPE"]).to eq("C")
    end

    it "runs the fatal build environment checks" do
      expect(Homebrew::Diagnostic).to receive(:checks).with(:fatal_setup_build_environment_checks)

      env.setup_build_environment
    end

    it "appends Xcode's tools to PATH when the Command Line Tools are not installed" do
      allow(MacOS::Xcode).to receive_messages(
        without_clt?:   true,
        prefix:         Pathname("/Applications/Xcode.app/Contents/Developer"),
        toolchain_path: Pathname("/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain"),
      )

      env.setup_build_environment

      expect(env["PATH"]).to end_with(
        "/Applications/Xcode.app/Contents/Developer/usr/bin:" \
        "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin",
      )
    end

    it "does not add Xcode's tools to PATH when the Command Line Tools are installed" do
      env.setup_build_environment

      expect(env["PATH"]).not_to include("Xcode.app")
    end

    it "uses the SDK the formula requires" do
      f = formula("testball", url: "https://brew.sh/testball-1.0.tar.gz")
      xcode_sdk_path = "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/SDKs/MacOSX14.sdk"
      allow(MacOS).to receive(:sdk_for_formula).with(f, nil, check_only_runtime_requirements: true)
                                               .and_return(OS::Mac::SDK.new(MacOSVersion.new("14"), xcode_sdk_path,
                                                                            :xcode))

      env.setup_build_environment(formula: f, testing_formula: true)

      expect(env["SDKROOT"]).to eq(xcode_sdk_path)
    end

    it "adds Homebrew's frameworks to the compiler, linker and CMake search paths", :aggregate_failures do
      frameworks = (HOMEBREW_PREFIX/"Frameworks").tap(&:mkpath)

      env.setup_build_environment

      expect(env["CPPFLAGS"]).to include("-F#{frameworks}")
      expect(env["LDFLAGS"]).to include("-F#{frameworks}")
      expect(env["CMAKE_FRAMEWORK_PATH"]).to eq("#{frameworks}:#{sdk_path}/System/Library/Frameworks")
    end

    context "with a formula that fails with Clang", :no_api do
      let(:f) do
        formula("testball") do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/testball-1.0.tar.gz"
          fails_with :clang
        end
      end

      it "raises an error when no other compiler is available" do
        expect { env.setup_build_environment(formula: f) }
          .to raise_error(CompilerSelectionError, /testball cannot be built with any available compilers/)
      end

      it "uses the default compiler when testing the formula" do
        env.setup_build_environment(formula: f, testing_formula: true)

        expect(env["CC"]).to end_with("clang")
      end

      it "uses another available compiler instead of the one named by HOMEBREW_CC" do
        allow(DevelopmentTools).to receive(:llvm_clang_version).and_return(Version.new("19.1.7"))
        env["HOMEBREW_CC"] = "clang"

        env.setup_build_environment(formula: f)

        expect(env.compiler).to eq(:llvm_clang)
      end
    end

    context "when a Homebrew GCC is requested with --cc", :no_api do
      it "selects it and appends its formula's tools to PATH", :aggregate_failures do
        stub_formula_loader(formula("gcc", url: "https://brew.sh/gcc-15.1.0.tar.gz"))
        versioned_gcc = formula("gcc@14", url: "https://brew.sh/gcc-14.2.0.tar.gz")
        stub_formula_loader(versioned_gcc)
        versioned_gcc.opt_prefix.mkpath

        env.setup_build_environment(cc: "gcc-14")

        expect(env.compiler).to eq("gcc-14")
        expect(env["PATH"]).to end_with(":#{versioned_gcc.opt_bin}")
      end
    end

    it "raises an error for an unknown --cc compiler" do
      expect { env.setup_build_environment(cc: "tcc") }.to raise_error(RuntimeError, "Invalid value for --cc: tcc")
    end

    it "raises an error when no SDK is installed" do
      allow(MacOS).to receive_messages(sdk: nil, sdk_path: nil)

      expect { env.setup_build_environment }
        .to raise_error(RuntimeError, "No macOS SDK found. Install Xcode or the Command Line Tools.")
    end
  end

  describe "#macosxsdk" do
    it "targets the given macOS version" do
      env.macosxsdk(MacOSVersion.new("13"))

      expect(env["CFLAGS"]).to eq("-mmacosx-version-min=13 -isysroot#{sdk_path}")
    end
  end

  describe "#remove_macosxsdk" do
    it "removes the SDK from the compiler flags and search paths", :aggregate_failures do
      env.macosxsdk

      env.remove_macosxsdk

      expect(env["SDKROOT"]).to be_nil
      expect(env["CPATH"]).to be_nil
      expect(env["CPPFLAGS"]).to be_nil
      expect(env["CFLAGS"]).not_to include("-isysroot")
      expect(env["LDFLAGS"]).not_to include("-isysroot", "-L#{HOMEBREW_PREFIX}/lib")
      expect(env["CMAKE_FRAMEWORK_PATH"]).to be_nil
    end

    it "restores CMAKE_PREFIX_PATH to the Homebrew prefix" do
      env.macosxsdk

      expect { env.remove_macosxsdk }
        .to change { env["CMAKE_PREFIX_PATH"] }.from("#{HOMEBREW_PREFIX}:#{sdk_path}/usr").to(HOMEBREW_PREFIX.to_s)
    end

    it "clears CMAKE_PREFIX_PATH when Homebrew is installed in /usr/local" do
      stub_const("HOMEBREW_PREFIX", Pathname("/usr/local"))
      env["CMAKE_PREFIX_PATH"] = "#{sdk_path}/usr"

      env.remove_macosxsdk

      expect(env["CMAKE_PREFIX_PATH"]).to be_nil
    end

    it "leaves CMAKE_PREFIX_PATH alone when no SDK is installed" do
      allow(MacOS).to receive(:sdk_path).and_return(nil)
      env["CMAKE_PREFIX_PATH"] = "/custom"

      env.remove_macosxsdk

      expect(env["CMAKE_PREFIX_PATH"]).to eq("/custom")
    end
  end

  describe "#no_weak_imports" do
    it "is disabled" do
      expect { env.no_weak_imports }.to raise_error(MethodDeprecatedError, /ENV\.no_weak_imports is disabled/)
    end

    it "still tells the linker to reject weak imports for a formula loaded from a keg" do
      call_from_keg_formula(:no_weak_imports)

      expect(env["LDFLAGS"]).to eq("-Wl,-no_weak_imports")
    end
  end

  describe "#libxml2" do
    it "still adds the SDK's headers for a formula loaded from a keg" do
      call_from_keg_formula(:libxml2)

      expect(env["CPPFLAGS"]).to eq("-I#{sdk_path}/usr/include/libxml2")
    end
  end

  describe "#no_fixup_chains" do
    it "is disabled" do
      expect { env.no_fixup_chains }.to raise_error(MethodDeprecatedError, /ENV\.no_fixup_chains is disabled/)
    end

    it "still tells a new enough linker not to use chained fixups for a formula loaded from a keg" do
      allow(DevelopmentTools).to receive(:ld64_version).and_return(Version.new("711"))

      call_from_keg_formula(:no_fixup_chains)

      expect(env["LDFLAGS"]).to eq("-Wl,-no_fixup_chains")
    end
  end
end
