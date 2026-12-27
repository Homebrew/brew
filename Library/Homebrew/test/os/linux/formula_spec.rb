# typed: strict
# frozen_string_literal: true

require "test/support/fixtures/testball"
require "formula"

RSpec.describe Formula do
  describe "#uses_from_macos" do
    before do
      allow(OS).to receive(:mac?).and_return(false)
    end

    describe "dependency declarations" do
      sig { returns(Formula) }
      let(:f) do
        formula "foo" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"

          uses_from_macos("foo")
        end
      end

      it "acts like #depends_on" do
        expect([f.class.stable.deps.first.name, f.class.head.deps.first.name]).to all(eq("foo"))
      end
    end

    context "with OS version specifications" do
      sig { returns(Formula) }
      let(:f) do
        formula "foo" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"

          uses_from_macos "foo", since: :sequoia
        end
      end

      it "ignores version restrictions" do
        expect([f.class.stable.deps.first.name, f.class.head.deps.first.name]).to all(eq("foo"))
      end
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
    test_each([
      [["foobar"], "foobar.so"],
      [["foobar", 2], "foobar.so.2"],
      [["foobar", nil], "foobar.so"],
      [["foobar", "*"], "foobar.so{,.*}"],
      [["*"], "*.so{,.*}"],
      [["*", 2], "*.so.2"],
      [["*", nil], "*.so{,.*}"],
      [["*", "*"], "*.so{,.*}"],
    ]) do |(args, expected)|
      it "generates a shared library name for #{args.inspect}" do
        expect(Testball.new.shared_library(*args)).to eq(expected)
      end
    end
  end
end
