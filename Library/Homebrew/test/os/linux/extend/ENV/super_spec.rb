# typed: true
# frozen_string_literal: true

require "extend/ENV"
require "extend/ENV/super"

RSpec.describe Superenv do
  subject(:env) { {}.extend(EnvActivation).extend(described_class) }

  let(:f) { formula("testball", url: "https://brew.sh/testball-1.0.tar.gz") }

  before do
    %w[binutils make].each do |name|
      allow(Formula).to receive(:[]).with(name).and_raise(FormulaUnavailableError.new(name))
    end
  end

  describe "#setup_build_environment" do
    it "links with Homebrew's dynamic linker when it is readable" do
      ld_so = HOMEBREW_PREFIX/"lib/ld.so"
      ld_so.dirname.mkpath
      FileUtils.touch ld_so

      env.setup_build_environment

      expect(env["HOMEBREW_DYNAMIC_LINKER"]).to eq(ld_so.to_s)
    end

    it "keeps the system dynamic linker without Homebrew's" do
      env.setup_build_environment

      expect(env["HOMEBREW_DYNAMIC_LINKER"]).to be_nil
    end

    it "adds the installed runtime dependencies' libraries to the rpath" do
      installed = formula("installed", url: "https://brew.sh/installed-1.0.tar.gz")
      installed.opt_lib.mkpath
      env.run_time_deps = [installed, formula("missing", url: "https://brew.sh/missing-1.0.tar.gz")]

      env.setup_build_environment

      expect(env["HOMEBREW_RPATH_PATHS"])
        .to eq("#{HOMEBREW_PREFIX}/opt/gcc/lib/gcc/current:#{installed.opt_lib}:#{HOMEBREW_PREFIX}/lib")
    end

    it "adds the installed binutils and make to PATH" do
      binutils = formula("binutils", url: "https://brew.sh/binutils-2.44.tar.gz")
      binutils.opt_bin.mkpath
      make = formula("make", url: "https://brew.sh/make-4.4.1.tar.gz")
      allow(Formula).to receive(:[]).with("binutils").and_return(binutils)
      allow(Formula).to receive(:[]).with("make").and_return(make)

      env.setup_build_environment

      expect(env["PATH"].split(File::PATH_SEPARATOR) & [binutils.opt_bin.to_s, make.opt_bin.to_s])
        .to eq([binutils.opt_bin.to_s])
    end

    it "builds without binutils and make when their formulae are unavailable" do
      env.setup_build_environment

      expect(env["PATH"]).not_to include("#{HOMEBREW_PREFIX}/opt")
    end

    it "searches GCC's own headers when building against a versioned glibc" do
      gcc_headers = [mktmpdir/"include", mktmpdir/"include-fixed"].each(&:mkpath)
      allow(Utils).to receive(:safe_popen_read).with("gcc", "--print-file-name=include")
                                               .and_return("#{gcc_headers.first}\n")
      allow(Utils).to receive(:safe_popen_read).with("gcc", "--print-file-name=include-fixed")
                                               .and_return("#{gcc_headers.last}\n")
      env.deps = [formula("glibc@2.17", url: "https://brew.sh/glibc-2.17.tar.gz")]

      env.setup_build_environment

      expect(env["HOMEBREW_ISYSTEM_PATHS"].split(File::PATH_SEPARATOR).last(2)).to eq(gcc_headers.map(&:to_s))
    end

    context "when building on ARM64" do
      before do
        allow(Hardware::CPU).to receive(:arm64?).and_return(true)
        allow(DevelopmentTools).to receive(:gcc_version).with("gcc").and_return(Version.new("13.3.0"))
      end

      it "enables branch protection with GCC 9 or newer" do
        env.setup_build_environment

        expect(env["HOMEBREW_CCCFG"]).to eq("b")
      end

      it "does not enable branch protection with an older GCC" do
        allow(DevelopmentTools).to receive(:gcc_version).with("gcc").and_return(Version.new("8.5.0"))

        env.setup_build_environment

        expect(env["HOMEBREW_CCCFG"]).to eq("")
      end

      it "supports 64K pages in jemalloc and disables cgo for a formula" do
        env.setup_build_environment(formula: f, cc: "gcc")

        expect(env).to include("JEMALLOC_SYS_WITH_LG_PAGE" => "16", "CGO_ENABLED" => "0")
      end

      it "leaves jemalloc and cgo alone without a formula" do
        env.setup_build_environment

        expect(env.keys).not_to include("JEMALLOC_SYS_WITH_LG_PAGE", "CGO_ENABLED")
      end
    end
  end
end
