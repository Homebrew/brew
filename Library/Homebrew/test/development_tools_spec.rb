# typed: strict
# frozen_string_literal: true

require "development_tools"
require "utils/curl"

RSpec.describe DevelopmentTools do
  sig { returns(T.class_of(DevelopmentTools)) }
  subject(:development_tools) { Class.new(described_class) }

  sig { params(path: Pathname).returns(Pathname) }
  def write_executable(path)
    path.dirname.mkpath
    path.write "#!/bin/sh\n"
    path.chmod 0755
    path
  end

  describe ".locate" do
    it "finds a tool that is only installed in the Homebrew prefix", :every_os do
      prefix = mktmpdir
      stub_const("HOMEBREW_PREFIX", prefix)
      tool = write_executable(prefix/"bin/homebrew-only-tool")

      expect(development_tools.locate("homebrew-only-tool")).to eq(tool)
    end
  end

  describe ".insecure_download_warning" do
    test_each([[true, "ca-certificates"], [false, "curl"]]) do |handles_certificates, package|
      it "recommends installing #{package} when curl handling most certificates is #{handles_certificates}" do
        allow(development_tools).to receive(:curl_handles_most_https_certificates?).and_return(handles_certificates)

        expect(development_tools.insecure_download_warning("the bottle")).to eq(
          "Using `--insecure` with curl to download the bottle because we need it to run " \
          "`brew install #{package}` in order to download securely from now on. " \
          "Checksums will still be verified.",
        )
      end
    end
  end

  describe ".needs_compiler_formula?" do
    it "is false on macOS", :needs_macos do
      expect(development_tools.needs_compiler_formula?).to be(false)
    end
  end

  describe ".needs_libc_formula?" do
    it "is false on macOS", :needs_macos do
      allow(described_class).to receive(:needs_libc_formula?).and_call_original

      expect(described_class.needs_libc_formula?).to be(false)
    end
  end

  describe ".ld64_version" do
    it "is only known on macOS", :every_os do
      expect(development_tools.ld64_version.null?).to be(!OS.mac?)
    end
  end

  describe ".ca_file_substitution_required?" do
    it "is true when brewed CA certificates are forced but not installed" do
      ENV["HOMEBREW_FORCE_BREWED_CA_CERTIFICATES"] = "1"
      stub_const("HOMEBREW_PREFIX", mktmpdir)

      expect(development_tools.ca_file_substitution_required?).to be(true)
    end

    it "is false when the forced brewed CA certificates are installed" do
      ENV["HOMEBREW_FORCE_BREWED_CA_CERTIFICATES"] = "1"
      prefix = mktmpdir
      stub_const("HOMEBREW_PREFIX", prefix)
      (prefix/"etc/ca-certificates").mkpath
      FileUtils.touch prefix/"etc/ca-certificates/cert.pem"

      expect(development_tools.ca_file_substitution_required?).to be(false)
    end

    it "is false when brewed CA certificates are not forced" do
      ENV.delete("HOMEBREW_FORCE_BREWED_CA_CERTIFICATES")
      stub_const("HOMEBREW_PREFIX", mktmpdir)

      expect(development_tools.ca_file_substitution_required?).to be(false)
    end
  end

  describe ".clang_version" do
    it "is null when the compiler does not report a Clang version" do
      allow(Utils).to receive(:popen_read_text).and_return("unknown compiler\n")

      expect(development_tools.clang_version).to be_null
    end
  end

  describe ".llvm_clang_version" do
    it "is null when LLVM Clang is not executable" do
      allow(Formula).to receive(:[]).with("llvm").and_return(instance_double(Formula, opt_prefix: mktmpdir))

      expect(development_tools.llvm_clang_version).to be_null
    end
  end

  describe ".host_gcc_path" do
    it "is the system GCC on macOS", :needs_macos do
      expect(development_tools.host_gcc_path).to eq(Pathname("/usr/bin/gcc"))
    end
  end

  describe ".gcc_version" do
    sig { returns(Pathname) }
    let(:prefix) { mktmpdir }

    before { stub_const("HOMEBREW_PREFIX", prefix) }

    it "reads the version from the preferred GCC formula" do
      gcc = write_executable(prefix/"opt/#{CompilerSelector.preferred_gcc}/bin/gcc-99")
      allow(Utils).to receive(:popen_read_text).with(gcc, "--version", err: :err)
                                               .and_return("gcc-99 (Homebrew GCC 99.1.0) 99.1.0\n")

      expect(development_tools.gcc_version("gcc-99")).to eq(Version.new("99.1.0"))
    end

    it "reads the version from a located compiler" do
      gcc = write_executable(prefix/"bin/gcc-99")
      allow(Utils).to receive(:popen_read_text).with(gcc, "--version", err: :err)
                                               .and_return("gcc-99 (Homebrew GCC 99.2.0) 99.2.0\n")

      expect(development_tools.gcc_version("gcc-99")).to eq(Version.new("99.2.0"))
    end

    it "is null when the compiler does not report a GCC version" do
      gcc = write_executable(prefix/"bin/gcc-99")
      allow(Utils).to receive(:popen_read_text).with(gcc, "--version", err: :err)
                                               .and_return("Apple clang version 17.0.0\n")

      expect(development_tools.gcc_version("gcc-99")).to be_null
    end
  end

  describe ".curl_substitution_required?" do
    before do
      allow(development_tools).to receive(:curl_handles_most_https_certificates?).and_return(false)
      stub_const("HOMEBREW_BREWED_CURL_PATH", mktmpdir/"curl")
      ENV["HOMEBREW_MINIMUM_CURL_VERSION"] = "7.41.0"
    end

    test_each([["7.40.0", true], ["7.41.0", false]]) do |version, required|
      it "requires substitution=#{required} when the selected curl is #{version}" do
        allow(Utils::Curl).to receive(:curl_version).and_return(Version.new(version))

        expect(development_tools.curl_substitution_required?).to eq(required)
      end
    end
  end

  describe ".llvm_clang_build_version" do
    it "deprecates the LLVM Clang probe" do
      allow(Formula).to receive(:[]).with("llvm").and_raise(FormulaUnavailableError.new("llvm"))

      expect { development_tools.llvm_clang_build_version }
        .to raise_error(MethodDeprecatedError, /DevelopmentTools\.llvm_clang_build_version.*--version/)
    end

    describe "compiler detection" do
      before do
        llvm_prefix = mktmpdir
        clang = llvm_prefix/"bin/clang"
        clang.dirname.mkpath
        clang.write "#!/bin/sh\n"
        clang.chmod 0755

        allow(development_tools).to receive(:odeprecated)
        allow(Formula).to receive(:[]).with("llvm").and_return(instance_double(Formula, opt_prefix: llvm_prefix))
        allow(Utils).to receive(:popen_read_text).with(clang, "--version", err: :err)
                                                 .and_return("clang version 21.1.0\n")
      end

      it "still returns the LLVM Clang version" do
        expect(development_tools.llvm_clang_build_version).to eq(Version.new("21.1.0"))
      end
    end

    it "still returns a null version when LLVM is unavailable" do
      allow(development_tools).to receive(:odeprecated)
      allow(Formula).to receive(:[]).with("llvm").and_raise(FormulaUnavailableError.new("llvm"))

      expect(development_tools.llvm_clang_build_version).to be_null
    end
  end

  describe ".clang_build_version" do
    it "uses the simulated macOS compiler build version" do
      require "os/mac/xcode"
      allow(Homebrew::SimulateSystem).to receive_messages(
        simulating?:                     true,
        simulating_or_running_on_macos?: true,
        current_os:                      :monterey,
        current_arch:                    :intel,
      )

      expect(development_tools.clang_build_version).to eq(Version.new("1400"))
    end
  end

  describe ".clear_version_cache" do
    sig { returns(Pathname) }
    let(:llvm_prefix) { mktmpdir }

    before do
      clang = llvm_prefix/"bin/clang"
      clang.dirname.mkpath
      clang.write "#!/bin/sh\n"
      clang.chmod 0755

      allow(Formula).to receive(:[]).with("llvm")
                                    .and_return(instance_double(Formula, opt_prefix: llvm_prefix))
      allow(Utils).to receive(:popen_read_text)
        .with(clang, "--version", err: :err)
        .and_return("clang version 21.1.0\n")
    end

    it "refreshes the LLVM Clang version after an upgrade" do
      development_tools.llvm_clang_version
      allow(Utils).to receive(:popen_read_text).with(llvm_prefix/"bin/clang", "--version", err: :err)
                                               .and_return("clang version 22.1.0\n")

      development_tools.clear_version_cache

      expect(development_tools.llvm_clang_version).to eq(Version.new("22.1.0"))
    end

    it "detects LLVM Clang when the formula becomes available" do
      allow(Formula).to receive(:[]).with("llvm").and_raise(FormulaUnavailableError.new("llvm"))
      development_tools.llvm_clang_version
      allow(Formula).to receive(:[]).with("llvm").and_return(instance_double(Formula, opt_prefix: llvm_prefix))

      development_tools.clear_version_cache

      expect(development_tools.llvm_clang_version).to eq(Version.new("21.1.0"))
    end

    it "forgets LLVM Clang when the formula becomes unavailable" do
      development_tools.llvm_clang_version
      allow(Formula).to receive(:[]).with("llvm").and_raise(FormulaUnavailableError.new("llvm"))

      development_tools.clear_version_cache

      expect(development_tools.llvm_clang_version).to be_null
    end
  end
end
