# typed: strict
# frozen_string_literal: true

require "linkage_checker"

RSpec.describe LinkageChecker do
  sig { returns(Formula) }
  let(:f) { formula("testball", url: "https://brew.sh/testball-1.0.tar.gz") }

  sig { returns(String) }
  def tool = "#{f.prefix}/bin/tool"

  sig { returns(String) }
  def missing_dylib = "/nonexistent/libmissing.dylib"

  sig { returns(CacheStoreDatabase[String, T::Hash[String, T.anything]]) }
  def linkage_database = CacheStoreDatabase[String, T::Hash[String, T.anything]].new(:linkage)

  # Caches the links of a formula's keg, so a checker reads them instead of scanning the keg for binaries.
  sig { params(links: T::Hash[String, T::Array[String]], formula: Formula).returns(Keg) }
  def keg_with(links, formula: f)
    formula.prefix.mkpath
    keg = Keg.new(formula.prefix)
    database = linkage_database
    LinkageCacheStore.new(keg.to_s, database).update!(keg_files_dylibs: links)
    database.write_if_dirty!
    keg
  end

  sig {
    params(links: T::Hash[String, T::Array[String]], formula: Formula, stop_at_untrusted: T::Boolean)
      .returns(LinkageChecker)
  }
  def checker_with(links, formula: f, stop_at_untrusted: false)
    described_class.new(keg_with(links, formula:), formula, cache_db: linkage_database, stop_at_untrusted:)
  end

  # `Keg.for` only needs a linked library to exist to find the keg that owns it.
  sig { params(name: String, tap: T.nilable(String)).returns(String) }
  def brewed_dylib(name, tap: nil)
    keg_path = HOMEBREW_CELLAR/name/"1.0"
    dylib = keg_path/"lib/lib#{name}.dylib"
    dylib.dirname.mkpath
    FileUtils.touch dylib
    if tap
      tab = Tab.empty
      tab.tabfile = keg_path/AbstractTab::FILENAME
      tab.tap = tap
      tab.write
    end
    dylib.to_s
  end

  sig { params(name: String).returns(String) }
  def system_dylib(name)
    dylib = mktmpdir/name
    FileUtils.touch dylib
    dylib.to_s
  end

  describe "::new" do
    it "treats existing libraries outside any keg as system libraries" do
      dylib = system_dylib("libsystem.dylib")

      expect(checker_with({ tool => [dylib] }).system_dylibs).to contain_exactly(dylib)
    end

    it "groups missing libraries under the formula that should provide them" do
      dylib = "#{HOMEBREW_PREFIX}/opt/missingdep/lib/libmissingdep.dylib"
      links = { tool => [dylib], "#{f.prefix}/bin/other-tool" => [dylib] }

      expect(checker_with(links).broken_deps).to eq({ "missingdep" => [dylib] })
    end

    it "reports missing libraries that no formula provides as broken", :every_os do
      expect(checker_with({ tool => [missing_dylib] }).broken_dylibs).to contain_exactly(missing_dylib)
    end

    it "treats missing libraries in macOS's shared cache as system libraries", :needs_macos do
      allow(MacOS::FFI).to receive(:dyld_shared_cache_contains_path).with(missing_dylib).and_return(true)

      expect(checker_with({ tool => [missing_dylib] }).system_dylibs).to contain_exactly(missing_dylib)
    end

    it "does not report missing system frameworks as broken" do
      links = { tool => ["/System/Library/Frameworks/Missing.framework/Versions/A/Missing"] }

      expect(checker_with(links).broken_dylibs).to be_empty
    end

    it "warns and still reports broken libraries when the keg's formula is unavailable", :aggregate_failures do
      keg = keg_with({ tool => [missing_dylib] })
      broken_dylibs = T.let(Set.new, T::Set[String])

      expect { broken_dylibs = described_class.new(keg, cache_db: linkage_database).broken_dylibs }
        .to output(/Formula unavailable: testball/).to_stderr
      expect(broken_dylibs).to contain_exactly(missing_dylib)
    end

    it "ignores missing libraries in julia's compiled cache" do
      julia = formula("julia", url: "https://brew.sh/julia-1.0.tar.gz")
      julia.prefix.mkpath
      links = {
        "#{julia.prefix.realpath}/share/julia/compiled/v1/cache.dylib" => ["/nonexistent/libcompiled.dylib"],
        "#{julia.prefix.realpath}/lib/libjulia.dylib"                  => [missing_dylib],
      }

      expect(checker_with(links, formula: julia).broken_dylibs).to contain_exactly(missing_dylib)
    end

    it "ignores missing libraries in cyan's bundled Python extras" do
      cyan = formula("cyan", url: "https://brew.sh/cyan-1.0.tar.gz")
      cyan.prefix.mkpath
      extras = "#{cyan.prefix.realpath}/libexec/lib/python3.13/site-packages/cyan/extras"
      links = {
        "#{extras}/extra.so"                        => ["/nonexistent/libextra.dylib"],
        "#{cyan.prefix.realpath}/lib/libcyan.dylib" => [missing_dylib],
      }

      expect(checker_with(links, formula: cyan).broken_dylibs).to contain_exactly(missing_dylib)
    end
  end

  context "with a formula that links to other kegs" do
    sig { returns(LinkageChecker) }
    subject(:checker) do
      checker_with({
        tool => [
          brewed_dylib("testball"),
          brewed_dylib("foo"),
          brewed_dylib("foo@2"),
          brewed_dylib("bar", tap: "user/repo"),
          brewed_dylib("zeta"),
          brewed_dylib("indirect"),
          brewed_dylib("tapped", tap: "user/repo"),
          brewed_dylib("nolink-b"),
          brewed_dylib("nolink-a"),
        ],
      })
    end

    sig { returns(Formula) }
    let(:f) do
      formula("testball") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/testball-1.0.tar.gz"
        depends_on "foo"
        depends_on "foo@2"
        depends_on "unused"
        depends_on "quiet" => :no_linkage
        depends_on "nolink-b" => :no_linkage
        depends_on "nolink-a" => :no_linkage
      end
    end

    before do
      %w[foo foo@2 unused quiet nolink-b nolink-a].each do |name|
        stub_formula_loader(formula(name, url: "https://brew.sh/#{name}-1.0.tar.gz"))
      end
      runtime_dependencies = %w[foo foo@2 indirect tapped].map do |name|
        formula(name, url: "https://brew.sh/#{name}-1.0.tar.gz")
      end
      allow(f).to receive(:runtime_formula_dependencies).and_return(runtime_dependencies)
    end

    it "lists linked formulae that are not declared dependencies, core formulae first", :aggregate_failures do
      expect(checker.undeclared_deps).to eq(["zeta", "user/repo/bar"])
      expect(checker.indirect_deps).to eq(["indirect", "user/repo/tapped"])
    end

    it "prints each linked library with the formula that owns it" do
      expect { checker.display_normal_output }.to output(
        a_string_including("#{HOMEBREW_CELLAR}/bar/1.0/lib/libbar.dylib (user/repo/bar)")
          .and(including("#{HOMEBREW_CELLAR}/foo/1.0/lib/libfoo.dylib (foo)")),
      ).to_stdout
    end

    it "prints declared dependencies without linkage, separating those tagged no_linkage" do
      expect { checker.display_normal_output }.to output(
        a_string_including("Dependencies with no linkage:\n  unused\n")
          .and(including("Homebrew dependencies not requiring linkage:\n  nolink-a\n  nolink-b\n  quiet\n")),
      ).to_stdout
    end

    it "prints linkage with dependencies tagged no_linkage as unexpected" do
      expect { checker.display_test_output }
        .to output(a_string_including("Unexpected linkage for no_linkage dependencies:\n  nolink-a\n  nolink-b\n"))
        .to_stdout
    end

    it "prints linkage with several versions of a formula as conflicting" do
      expect { checker.display_test_output }
        .to output(a_string_including("Conflicting libraries:\n  foo\n  foo@2\n")).to_stdout
    end

    it "prints nothing when output is disabled" do
      expect { checker.display_test_output(puts_output: false) }.not_to output.to_stdout
    end

    it "only counts dependency issues as broken linkage in test mode", :aggregate_failures do
      expect(checker.broken_library_linkage?).to be(false)
      expect(checker.broken_library_linkage?(test: true)).to be(true)
    end

    context "when a dependency's tap is untrusted" do
      before do
        allow(Formula).to receive(:[]).and_call_original
        allow(Formula).to receive(:[]).with("unused").and_raise(Homebrew::UntrustedTapError)
      end

      it "raises the error" do
        expect { checker }.to raise_error(Homebrew::UntrustedTapError)
      end

      it "does not list the dependency as lacking linkage when stopping at untrusted taps" do
        untrusted_checker = checker_with({}, stop_at_untrusted: true)

        expect { untrusted_checker.display_normal_output }
          .to output(a_string_including("Dependencies with no linkage:\n  foo\n  foo@2\nHomebrew dependencies"))
          .to_stdout
      end
    end
  end

  describe "#display_reverse_output" do
    it "prints the keg's files under each library they link to" do
      first_dylib = system_dylib("liba.dylib")
      second_dylib = system_dylib("libb.dylib")
      first_dylib, second_dylib = [first_dylib, second_dylib].sort
      links = { tool => [second_dylib, first_dylib], "#{f.prefix}/lib/libtestball.dylib" => [second_dylib] }

      expect { checker_with(links).display_reverse_output }.to output(<<~EOS).to_stdout
        #{first_dylib}
          bin/tool

        #{second_dylib}
          bin/tool
          lib/libtestball.dylib
      EOS
    end

    it "prints nothing for a keg without linked libraries" do
      expect { checker_with({}).display_reverse_output }.not_to output.to_stdout
    end
  end

  context "with a library that references variable install names", :needs_macos do
    sig { returns(LinkageChecker) }
    subject(:checker) do
      checker_with({ library => ["@rpath/libfoo.dylib", "@executable_path/../lib/libbar.dylib"] })
    end

    sig { returns(String) }
    let(:library) { (TEST_FIXTURE_DIR/"mach/x86_64.dylib").to_s }

    it "prints @rpath references" do
      expect { checker.display_normal_output }
        .to output(a_string_including("@rpath-referenced libraries:\n  @rpath/libfoo.dylib\n")).to_stdout
    end

    it "prints files without an rpath and @executable_path references in strict test mode" do
      expect { checker.display_test_output(strict: true) }.to output(<<~EOS).to_stdout
        Files with missing rpath:
          #{library}
        @executable_path references in libraries:
          @executable_path/../lib/libbar.dylib
      EOS
    end

    it "does not print strict issues in test mode" do
      expect { checker.display_test_output }.not_to output.to_stdout
    end

    it "only counts them as broken linkage in strict test mode", :aggregate_failures do
      expect(checker.broken_library_linkage?(test: true)).to be(false)
      expect(checker.broken_library_linkage?(test: true, strict: true)).to be(true)
    end
  end
end
