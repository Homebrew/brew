# typed: strict
# frozen_string_literal: true

require "test/support/fixtures/testball"
require "formula"

RSpec.describe Formula do
  describe "#uses_from_macos" do
    before do
      allow(OS).to receive(:mac?).and_return(false)
    end

    it "acts like #depends_on" do
      f = formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"

        uses_from_macos("foo")
      end

      expect([f.class.stable.deps.first.name, f.class.head.deps.first.name]).to all(eq("foo"))
    end

    it "ignores OS version specifications" do
      f = formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"

        uses_from_macos "foo", since: :sequoia
      end

      expect([f.class.stable.deps.first.name, f.class.head.deps.first.name]).to all(eq("foo"))
    end
  end

  describe "#on_linux" do
    context "with a Linux-only dependency" do
      sig { returns(Formula) }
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

      it "adds the dependency only on Linux", :aggregate_failures do
        expect(f.class.stable.deps[0].name).to eq("hello_both")
        expect(f.class.stable.deps[1].name).to eq("hello_linux")
        expect(f.class.stable.deps[2]).to be_nil
      end
    end

    context "with a Linux-only patch" do
      sig { returns(Formula) }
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

      it "adds the patch only on Linux" do
        patch = f.patchlist.grep(ExternalPatch).fetch(0)
        expect([f.patchlist.length, patch.strip, patch.url]).to eq([1, :p1, "patch_linux"])
      end
    end

    context "with a resource block" do
      sig { returns(Formula) }
      let(:f) do
        formula do
          T.bind(self, T.class_of(Formula))
          homepage "https://brew.sh"

          url "https://brew.sh/test-0.1.tbz"
          sha256 TEST_SHA256

          resource "test_resource" do
            on_linux { url "on_linux" }
          end
        end
      end

      it "applies on_linux inside the resource" do
        expect([f.resources.length, f.resources.first&.url]).to eq([1, "on_linux"])
      end
    end
  end

  describe "implicit glibc dependency" do
    sig { void }
    def clear_global_dep_tree
      allow(DevelopmentTools).to receive_messages(needs_build_formulae?: false, needs_libc_formula?: false)
      collector = DependencyCollector.new
      # Sorbet does not know that Linux prepends this method.
      collector.global_dep_tree.clear if collector.is_a?(OS::Linux::DependencyCollector)
    end

    before do
      clear_global_dep_tree
      glibc = formula("glibc") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/glibc-2.39.tar.gz"
        depends_on "linux-headers@5.15" => :build
      end
      allow(described_class).to receive(:[]) { |name| raise FormulaUnavailableError, name }
      allow(described_class).to receive(:[]).with("glibc").and_return(glibc)
      allow(DevelopmentTools).to receive_messages(needs_build_formulae?: true, needs_libc_formula?: true)
    end

    after { clear_global_dep_tree }

    it "is added to a formula when the host glibc is too old" do
      f = formula("testball", url: "https://brew.sh/testball-0.1.tar.gz")

      expect(f.deps).to eq([Dependency.new("glibc", [:implicit])])
    end

    test_each(%w[2.17 2.13]) do |version|
      it "keeps glibc@#{version} independent of the current glibc and GCC" do
        allow(described_class).to receive(:[]).with("gcc").and_return(instance_double(Formula, deps: []))
        f = formula("glibc@#{version}") do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/glibc-#{version}.tar.gz"
          depends_on "linux-headers@4.4" => :build
        end

        expect(f.deps).to eq([Dependency.new("linux-headers@4.4", [:build])])
      end
    end

    it "is not added to another version of a formula that glibc itself depends on" do
      allow(CoreTap.instance).to receive(:prefix_to_versioned_formulae_names)
        .and_return("linux-headers" => ["linux-headers@5.15", "linux-headers@6.1"])

      expect(formula("linux-headers@6.1", url: "https://brew.sh/linux-headers-6.1.tar.gz").deps).to be_empty
    end

    it "is not added to a formula that glibc itself depends on under an alias" do
      allow(CoreTap.instance).to receive(:alias_reverse_table)
        .and_return("kernel-headers" => ["linux-headers@5.15"])

      expect(formula("kernel-headers", url: "https://brew.sh/kernel-headers-5.15.tar.gz").deps).to be_empty
    end
  end

  describe "#common_sandbox_env" do
    it "does not force Java headless" do
      f = Testball.new
      expect(f.common_sandbox_env(mktmpdir)[:_JAVA_OPTIONS]).to eq(
        "-Duser.home=#{Homebrew::PackageManagerCache.path("java_cache")} -Djava.io.tmpdir=#{HOMEBREW_TEMP}",
      )
    end
  end

  describe "#test_sandbox_env" do
    it "does not pass options to the java launcher" do
      f = Testball.new
      expect(f.test_sandbox_env(mktmpdir)).not_to have_key(:JDK_JAVA_OPTIONS)
    end
  end

  describe "#shared_library" do
    it "generates a shared library string", :aggregate_failures do
      f = Testball.new
      expect(f.shared_library("foobar")).to eq("foobar.so")
      expect(f.shared_library("foobar", 2)).to eq("foobar.so.2")
      expect(f.shared_library("foobar", nil)).to eq("foobar.so")
      expect(f.shared_library("foobar", "*")).to eq("foobar.so{,.*}")
      expect(f.shared_library("*")).to eq("*.so{,.*}")
      expect(f.shared_library("*", 2)).to eq("*.so.2")
      expect(f.shared_library("*", nil)).to eq("*.so{,.*}")
      expect(f.shared_library("*", "*")).to eq("*.so{,.*}")
    end
  end

  describe "#loader_path" do
    it "is the dynamic linker's placeholder for the directory of the binary" do
      expect(Testball.new.loader_path).to eq("$ORIGIN")
    end
  end
end
