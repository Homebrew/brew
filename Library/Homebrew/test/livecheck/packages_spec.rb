# typed: strict
# frozen_string_literal: true

require "livecheck/livecheck"

RSpec.describe Homebrew::Livecheck::Packages do
  sig { returns(T.class_of(Homebrew::Livecheck)) }
  def livecheck = Homebrew::Livecheck

  describe "#current_version" do
    sig { returns(Formula) }
    def head_only_formula
      formula("test-head-only") do
        T.bind(self, T.class_of(Formula))
        head "https://github.com/Homebrew/brew.git", branch: "main"
      end
    end

    it "returns the installed commit of a HEAD-only formula" do
      f = head_only_formula
      (f.rack/"HEAD-abc1234/bin").mkpath

      expect(livecheck.current_version(f)).to eq(Version.new("abc1234"))
    end

    it "returns nil for a HEAD-only formula that is not installed" do
      expect(livecheck.current_version(head_only_formula)).to be_nil
    end

    it "returns the version of a cask" do
      cask = Cask::Cask.new("test") { version "1.2.3,4" }

      expect(livecheck.current_version(cask)).to eq(Version.new("1.2.3,4"))
    end

    it "returns the version of a resource" do
      resource = Resource.new("foo") { url "https://brew.sh/foo-1.0.tar.gz" }

      expect(livecheck.current_version(resource)).to eq(Version.new("1.0"))
    end
  end

  describe "#load_other_tap_strategies" do
    it "loads the strategies of taps other than the core taps" do
      tap = Tap.fetch("homebrew", "foo")
      # A marker rather than a strategy class, which would stay defined for later examples.
      write_test_file(tap.path/"livecheck/strategy/marker.rb", 'ENV["HOMEBREW_TEST_TAP_STRATEGY"] = "loaded"')
      formulae = %w[one two].map { |name| formula(name, tap:, url: "https://brew.sh/#{name}-1.0.tgz") }

      livecheck.load_other_tap_strategies(formulae)

      expect(ENV.fetch("HOMEBREW_TEST_TAP_STRATEGY", nil)).to eq("loaded")
    end
  end

  describe "#resolve_livecheck_reference" do
    sig { params(name: String, reference: String).returns(Formula) }
    def formula_referencing(name, reference)
      write_test_file(CoreTap.instance.new_formula_path(name), <<~RUBY)
        class #{Formulary.class_s(name)} < Formula
          url "https://brew.sh/#{name}-1.0.tgz"
          livecheck { formula "#{reference}" }
        end
      RUBY
      Formulary.factory(name)
    end

    it "rejects a circular reference" do
      one = formula_referencing("cycle-a", "cycle-b")
      formula_referencing("cycle-b", "cycle-a")

      expect { livecheck.resolve_livecheck_reference(one) }
        .to raise_error(RuntimeError, "Circular formula/cask reference encountered")
    end

    it "prints the chain of a circular reference when debugging" do
      one = formula_referencing("cycle-a", "cycle-b")
      formula_referencing("cycle-b", "cycle-a")

      expect { livecheck.resolve_livecheck_reference(one, debug: true) }
        .to raise_error(RuntimeError).and output("Reference Chain:\ncycle-a\ncycle-b\ncycle-a\n").to_stdout
    end
  end
end
