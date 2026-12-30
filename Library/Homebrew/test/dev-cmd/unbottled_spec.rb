# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/unbottled"

RSpec.describe Homebrew::DevCmd::Unbottled do
  # Makes a formula loadable by name, with a bottle for `arm64_sequoia` only when `bottled`.
  sig {
    params(name: String, bottled: T::Boolean, dependencies: T::Array[String], optional_dependency: T.nilable(String))
      .returns(Formula)
  }
  def loadable_formula(name, bottled: false, dependencies: [], optional_dependency: nil)
    f = formula(name) do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh/#{name}-1.0.tgz"
      dependencies.each { |dependency| depends_on dependency }
      depends_on optional_dependency => :optional if optional_dependency
      bottle { sha256 arm64_sequoia: "d7b8e9c6b2a3f41e5d0c9a8b7f6e5d4c3b2a1908f7e6d5c4b3a29180f7e6d5c4" } if bottled
    end
    stub_formula_loader(f)
    f
  end

  sig { params(args: String, named: T::Array[Formula]).void }
  def run_unbottled(*args, named: [])
    command = described_class.new(["--tag=arm64_sequoia", *args, *named.map(&:name)])
    allow(command.args.named).to receive(:to_formulae).and_return(named) if named.present?
    command.run
  end

  it_behaves_like "parseable arguments"

  test_each_hash({ tahoe:         "doesn't support this macOS",
                   arm64_tahoe:   "ready to bottle",
                   aarch64_tahoe: "ready to bottle" }) do |tag, status|
    it "checks Xcode compatibility for the #{tag} target" do
      command = described_class.new(["--tag=#{tag}", "testball"])
      xcode_formula = formula("testball") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/testball-1.0.tgz"
        depends_on xcode: ["27.0", :build]
      end
      allow(command.args.named).to receive(:to_formulae).and_return([xcode_formula])

      expect { command.run }.to output(/testball: #{status}/).to_stdout
    end
  end

  test_each([
    ["x86_64_linux", :macos, "requires macOS"],
    ["x86_64_linux", { arch: :arm64 }, "doesn't support x86_64 Linux"],
    ["arm64_sequoia", :linux, "requires Linux"],
    ["arm64_sequoia", :macos, "ready to bottle"],
    ["arm64_sequoia", { macos: :tahoe }, "doesn't support this macOS"],
    ["arm64_sequoia", { arch: :x86_64 }, "doesn't support this macOS"],
    ["arm64_sequoia", Class.new(Requirement), "ready to bottle"],
  ]) do |tag, requirement, status|
    it "prints \"#{status}\" for the #{tag} target of a formula that depends on #{requirement.inspect}" do
      command = described_class.new(["--tag=#{tag}", "testball"])
      requiring_formula = formula("testball") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/testball-1.0.tgz"
        depends_on requirement
      end
      allow(command.args.named).to receive(:to_formulae).and_return([requiring_formula])

      expect { command.run }.to output(/testball: #{status}/).to_stdout
    end
  end

  it "raises an error for a tag without a known architecture" do
    expect { described_class.new(["--tag=all"]).run }.to raise_error(RuntimeError, "Unknown arch all.")
  end

  context "with named formulae" do
    it "prints that a formula with a bottle for the tag is already bottled" do
      expect { run_unbottled(named: [loadable_formula("testball", bottled: true)]) }
        .to output(/^testball: already bottled$/).to_stdout
    end

    it "prints only the dependencies that lack a bottle for the tag" do
      loadable_formula("bottled-dep", bottled: true)
      loadable_formula("unbottled-dep")
      testball = loadable_formula("testball", dependencies: ["bottled-dep", "unbottled-dep"])

      expect { run_unbottled(named: [testball]) }.to output(/^testball: unbottled deps: unbottled-dep$/).to_stdout
    end
  end

  describe "--total" do
    it "prints how many of the formulae that should be bottled lack a bottle for the tag" do
      allow(Formula).to receive(:all).and_return([
        loadable_formula("bottled", bottled: true),
        loadable_formula("unbottled"),
        loadable_formula("portable-ruby"),
      ])

      expect { run_unbottled("--total") }.to output(<<~EOS).to_stdout
        ==> Getting formulae...
        ==> Populating dependency tree...
        ==> Unbottled :arm64_sequoia formulae
        1/2 remaining.
      EOS
    end
  end

  describe "--dependents" do
    it "prints unbottled formulae sorted by their number of dependents, ignoring optional dependencies" do
      loadable_formula("extra")
      allow(Formula).to receive(:all).and_return([
        loadable_formula("tool", dependencies: ["app"]),
        loadable_formula("lib"),
        loadable_formula("app", dependencies: ["lib"], optional_dependency: "extra"),
      ])

      expect { run_unbottled("--dependents") }.to output(<<~EOS).to_stdout
        ==> Getting formulae...
        ==> Populating dependency tree...
        ==> :arm64_sequoia bottle status (sorted by number of dependents)
        lib (2 dependents): ready to bottle
        app (1 dependents): unbottled deps: lib
        tool (0 dependents): unbottled deps: lib app
      EOS
    end

    it "prints that no unbottled dependencies were found when every formula is ready to bottle" do
      allow(Formula).to receive(:all).and_return([loadable_formula("lib")])

      expect { run_unbottled("--dependents") }
        .to output(/^lib \(0 dependents\): ready to bottle\nNo unbottled dependencies found\.$/).to_stdout
    end
  end

  context "without named formulae or a sort option" do
    it "prints each formula in the analytics data once with its install count" do
      lib = loadable_formula("lib")
      allow(Formula).to receive(:all).and_return([lib])
      allow(Formula).to receive(:[]).and_call_original
      allow(Formula).to receive(:[]).with("removed").and_raise(FormulaUnavailableError.new("removed"))
      allow(Homebrew::API::Analytics).to receive(:fetch).with("install", 90).and_return({
        "items" => [
          { "formula" => "lib", "count" => "2,000" },
          { "formula" => "lib --HEAD", "count" => "30" },
          { "formula" => "user/tap/lib", "count" => "20" },
          { "formula" => "removed", "count" => "10" },
        ],
      })

      expect { run_unbottled }.to output(<<~EOS).to_stdout
        ==> Getting formulae...
        ==> Getting analytics data...
        ==> Populating dependency tree...
        ==> :arm64_sequoia bottle status (sorted by installs in the last 90 days; top 10,000 only)
        lib (2,000 installs): ready to bottle
        No unbottled dependencies found.
      EOS
    end

    it "raises a usage error when no analytics data is available" do
      allow(Homebrew::API::Analytics).to receive(:fetch).and_return({})

      expect { run_unbottled }.to raise_error(UsageError, /default sort by analytics data requires/)
    end
  end

  describe "--lost" do
    it "raises a usage error when formulae are named" do
      expect { run_unbottled("--lost", "testball") }
        .to raise_error(UsageError, /`brew unbottled --lost` cannot be used with formula arguments!/)
    end

    it "raises a usage error when homebrew/core is not tapped" do
      allow(CoreTap.instance).to receive(:installed?).and_return(false)

      expect { run_unbottled("--lost") }
        .to raise_error(UsageError, %r{`brew unbottled --lost` requires `homebrew/core` to be tapped locally!})
    end

    it "prints the newest commit that removed each formula's bottle for the tag without replacing it" do
      allow(CoreTap.instance).to receive(:formula_renames).and_return({ "oldname" => "newname" })
      allow(Utils).to receive(:safe_popen_read)
        .with("git", "log", "--patch", "--no-ext-diff", "-G^ +sha256.* arm64_sequoia: ", "--since=@{'1 week ago'}")
        .and_yield(StringIO.new(<<~EOS))
          commit #{"1" * 40}
          diff --git a/Formula/l/lost.rb b/Formula/l/lost.rb
          -    sha256 cellar: :any, arm64_sequoia: "abc"
          commit #{"2" * 40}
          diff --git a/Formula/r/rebottled.rb b/Formula/r/rebottled.rb
          -    sha256 arm64_sequoia: "abc"
          +    sha256 arm64_sequoia: "def"
          commit #{"3" * 40}
          diff --git a/Formula/u/universal.rb b/Formula/u/universal.rb
          -    sha256 cellar: :any_skip_relocation, arm64_sequoia: "abc"
          +    sha256 cellar: :any_skip_relocation, all: "def"
          commit #{"4" * 40}
          diff --git a/Formula/l/lost.rb b/Formula/l/lost.rb
          -    sha256 arm64_sequoia: "abc"
          commit #{"5" * 40}
          diff --git a/Formula/o/oldname.rb b/Formula/o/oldname.rb
          -    sha256 arm64_sequoia: "abc"
        EOS

      expect { run_unbottled("--lost") }.to output(<<~EOS).to_stdout
        ==> :arm64_sequoia lost bottles
        #{"1" * 40}: bottle lost for lost
        #{"5" * 40}: bottle lost for newname
      EOS
    end
  end

  it "prints that an unbottled formula with no dependencies is ready to bottle", :integration_test do
    setup_test_formula "testball"

    expect { brew "unbottled", "testball" }
      .to output(/testball: ready to bottle/).to_stdout
      .and not_to_output.to_stderr
      .and be_a_success
  end
end
