# typed: true
# frozen_string_literal: true

require "test/support/fixtures/testball"
require "formula"

RSpec.describe Formula do
  describe "#change_dylib_id" do
    subject(:f) do
      formula "dylib-id-test" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
    end

    let(:dylib) { f.lib/"libfoo.1.dylib" }

    before do
      dylib.dirname.mkpath
      FileUtils.touch dylib
    end

    after { f.prefix.rmtree }

    it "uses the explicit source and dylib ID" do
      unversioned_dylib = f.lib/"libfoo.dylib"
      FileUtils.ln_s dylib, unversioned_dylib
      expect(Homebrew::InstallSteps).to receive(:change_dylib_id)
        .with(unversioned_dylib, f.opt_lib/"libfoo.dylib", resolve_source: false)

      f.change_dylib_id unversioned_dylib, f.opt_lib/"libfoo.dylib"
    end

    it "can resolve the source symlink and codesigns on ARM" do
      unversioned_dylib = f.lib/"libfoo.dylib"
      FileUtils.ln_s dylib, unversioned_dylib
      expect(Homebrew::InstallSteps).to receive(:change_dylib_id)
        .with(unversioned_dylib, "@rpath/libfoo.dylib", resolve_source: true)

      f.change_dylib_id unversioned_dylib, "@rpath/libfoo.dylib", resolve_source: true
    end
  end

  describe "#deuniversalize_machos" do
    subject(:f) do
      formula "deuniversalize-test" do
        T.bind(self, T.class_of(Formula))
        url "foo-2.0"
        version "2.0"
      end
    end

    let(:dylib) { f.lib/"libfoo.dylib" }

    before do
      allow(Hardware::CPU).to receive_messages(arch: :x86_64, arm?: false)
      dylib.dirname.mkpath
      FileUtils.cp dylib_path("fat"), dylib
    end

    after do
      FileUtils.rm_f f.opt_prefix
      FileUtils.rm_rf f.rack
    end

    it "thins the keg being installed when an older keg is opt-linked" do
      old_keg = f.rack/"1.0"
      (old_keg/"lib").mkpath
      FileUtils.cp dylib_path("x86_64"), old_keg/"lib/libfoo.dylib"
      Keg.new(old_keg).optlink

      f.deuniversalize_machos

      expect(MachOPathname.wrap(dylib).arch).to eq(:x86_64)
    end

    it "falls back to the installed keg when the formula's keg is not installed" do
      FileUtils.rm_rf f.prefix
      old_dylib = f.rack/"1.0/lib/libfoo.dylib"
      old_dylib.dirname.mkpath
      FileUtils.cp dylib_path("fat"), old_dylib
      Keg.new(f.rack/"1.0").optlink

      f.deuniversalize_machos

      expect(MachOPathname.wrap(old_dylib).arch).to eq(:x86_64)
    end
  end

  describe "#uses_from_macos" do
    before do
      allow(OS).to receive(:mac?).and_return(true)
      allow(OS::Mac).to receive(:version).and_return(MacOSVersion.from_symbol(:sonoma))
    end

    context "with a supported macOS version" do
      let(:f) do
        formula "foo" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"

          uses_from_macos("foo", since: :big_sur)
        end
      end

      it "adds a macOS dependency to all specs if the OS version meets requirements", :aggregate_failures do
        [f.class.stable, f.class.head].each do |spec|
          expect(spec.deps).to be_empty
          expect(spec.declared_deps).not_to be_empty
          expect(spec.declared_deps.first.name).to eq("foo")
        end
      end
    end

    context "with an older macOS version" do
      let(:f) do
        formula "foo" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"

          uses_from_macos("foo", since: :tahoe)
        end
      end

      it "adds a dependency to any spec if the OS version doesn't meet requirements", :aggregate_failures do
        [f.class.stable, f.class.head].each do |spec|
          expect(spec.deps).not_to be_empty
          expect(spec.deps.first.name).to eq("foo")
          expect(spec.declared_deps).not_to be_empty
        end
      end
    end
  end

  describe "#on_macos" do
    context "with a macOS dependency" do
      let(:f) do
        formula(url: "https://brew.sh/test-0.1.tbz") do
          T.bind(self, T.class_of(Formula))
          homepage "https://brew.sh"

          sha256 TEST_SHA256

          depends_on "hello_both"

          on_macos { depends_on "hello_macos" }

          on_linux { depends_on "hello_linux" }
        end
      end

      it "adds the dependency only on macOS", :aggregate_failures do
        expect(f.class.stable.deps[0].name).to eq("hello_both")
        expect(f.class.stable.deps[1].name).to eq("hello_macos")
        expect(f.class.stable.deps[2]).to be_nil
      end
    end

    context "with a macOS patch" do
      let(:f) do
        formula do
          T.bind(self, T.class_of(Formula))
          homepage "https://brew.sh"

          url "https://brew.sh/test-0.1.tbz"
          sha256 TEST_SHA256

          patch do
            on_macos { url "patch_macos" }

            on_linux { url "patch_linux" }
          end
        end
      end

      it "adds the patch only on macOS" do
        expect([f.patchlist.length, f.patchlist.first.strip, f.patchlist.first.url]).to eq([1, :p1, "patch_macos"])
      end
    end

    context "with a resource block" do
      let(:f) do
        formula do
          T.bind(self, T.class_of(Formula))
          homepage "https://brew.sh"

          url "https://brew.sh/test-0.1.tbz"
          sha256 TEST_SHA256

          resource "test_resource" do
            on_macos { url "resource_macos" }
          end
        end
      end

      it "uses on_macos within the resource" do
        expect([f.resources.length, f.resources.first.url]).to eq([1, "resource_macos"])
      end
    end
  end

  describe "#common_sandbox_env" do
    it "runs Java headless because the sandbox denies WindowServer access" do
      f = Testball.new
      expect(f.common_sandbox_env(mktmpdir)[:_JAVA_OPTIONS]).to eq(
        "-Duser.home=#{Homebrew::PackageManagerCache.path("java_cache")} " \
        "-Djava.io.tmpdir=#{HOMEBREW_TEMP} -Djava.awt.headless=true",
      )
    end
  end

  describe "#test_sandbox_env" do
    it "tells the java launcher to skip jar splash screens" do
      f = Testball.new
      expect(f.test_sandbox_env(mktmpdir)[:JDK_JAVA_OPTIONS]).to eq("-Djava.awt.headless=true")
    end

    it "keeps the common sandbox environment" do
      f = Testball.new
      testpath = mktmpdir
      expect(f.test_sandbox_env(testpath)).to include(
        f.common_sandbox_env(testpath).except(:GIT_CONFIG_GLOBAL),
      )
    end
  end

  describe "#shared_library" do
    it "generates a shared library string", :aggregate_failures do
      f = Testball.new
      expect(f.shared_library("foobar")).to eq("foobar.dylib")
      expect(f.shared_library("foobar", 2)).to eq("foobar.2.dylib")
      expect(f.shared_library("foobar", nil)).to eq("foobar.dylib")
      expect(f.shared_library("foobar", "*")).to eq("foobar{,.*}.dylib")
      expect(f.shared_library("*")).to eq("*.dylib")
      expect(f.shared_library("*", 2)).to eq("*.2.dylib")
      expect(f.shared_library("*", nil)).to eq("*.dylib")
      expect(f.shared_library("*", "*")).to eq("*.dylib")
    end
  end

  describe "#std_cmake_args" do
    subject(:f) { Testball.new }

    it "uses the macOS SDK for the formula" do
      sdk = instance_double(OS::Mac::SDK, path: Pathname("/Library/Developer/CommandLineTools/SDKs/MacOSX15.sdk"))
      allow(MacOS).to receive(:sdk_for_formula).with(f).and_return(sdk)

      expect(f.std_cmake_args)
        .to include("-DCMAKE_OSX_SYSROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX15.sdk")
    end

    it "raises an error without a macOS SDK" do
      allow(MacOS).to receive(:sdk_for_formula).with(f).and_return(nil)

      expect { f.std_cmake_args }
        .to raise_error(RuntimeError, "No macOS SDK found. Install Xcode or the Command Line Tools.")
    end
  end
end
