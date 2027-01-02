# typed: true
# frozen_string_literal: true

require "utils/ast"

RSpec.describe Utils::AST::CaskAST do
  subject(:cask_ast) do
    described_class.new <<~RUBY
      cask "foo" do
        version "1.0"
        sha256 "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

        url "https://brew.sh/foo-\#{version}.dmg"
        name "Foo"

        on_arm do
          version "1.1"
          sha256 :no_check
        end
      end
    RUBY
  end

  describe ".valid_bump?" do
    let(:original) do
      <<~RUBY
        cask "foo" do
          version "1.0,10"
          sha256 arm:   "#{"a" * 64}",
                 intel: "#{"b" * 64}"

          url "https://brew.sh/foo-\#{version.csv.first}.dmg"
          name "Foo"

          depends_on macos: :ventura

          app "Foo.app"
        end
      RUBY
    end

    let(:updated) { original.sub("1.0,10", "1.0.1,2").sub("a" * 64, "c" * 64).sub("b" * 64, "d" * 64) }
    let(:without_minimum) { original.sub("  depends_on macos: :ventura\n\n", "") }
    let(:hosts) { ["  host = \"example.org\"\n", "  host = \"brew.sh\"\n"] }

    it "accepts release data and rejects changes to the download or artifacts" do
      changes = [updated, updated.sub("brew.sh", "example.org"), updated.sub("Foo.app", "Bar.app")]
      expect(changes.map { |source| described_class.valid_bump?(original, source, version: "1.0.1,2") })
        .to eq([true, false, false])
    end

    it "requires the proposed version to be a strict increase over the checkout" do
      results = %w[0.9,20 1.0,10 1.0.1,2].map do |version|
        described_class.valid_bump?(original, updated.sub("1.0.1,2", version), version:)
      end
      expect([*results, described_class.valid_bump?(original, updated, version: "1.0.2")])
        .to eq([false, false, true, false])
    end

    it "rejects malformed versions and checksums" do
      changes = { updated.sub("1.0.1,2", "1.0.1/2") => "1.0.1/2", updated.sub("c" * 64, "c" * 63) => "1.0.1,2" }
      expect(changes.map { |source, version| described_class.valid_bump?(original, source, version:) })
        .to eq([false, false])
    end

    it "accepts a bump of only one architecture's version and checksum" do
      checkout = <<~RUBY
        cask "foo" do
          on_arm do
            version "1.0"
            sha256 "#{"a" * 64}"
          end
          on_intel do
            version "1.0"
            sha256 "#{"b" * 64}"
          end

          url "https://brew.sh/foo-\#{version}.dmg"
        end
      RUBY
      source = checkout.sub("1.0", "1.1").sub("a" * 64, "c" * 64)
      changes = [source, source.sub("b" * 64, "d" * 64)]
      expect(changes.map { |change| described_class.valid_bump?(checkout, change, version: "1.1") })
        .to eq([true, false])
    end

    it "accepts a bump of only one architecture nested in another block" do
      checkout = <<~RUBY
        cask "foo" do
          on_macos do
            on_arm do
              version "1.0"
            end
            on_intel do
              version "1.0"
            end
          end
          sha256 arm: "#{"a" * 64}", intel: "#{"b" * 64}"
        end
      RUBY
      source = checkout.sub("1.0", "1.1").sub("a" * 64, "c" * 64)
      changes = [source, source.sub("b" * 64, "d" * 64)]
      expect(changes.map { |change| described_class.valid_bump?(checkout, change, version: "1.1") })
        .to eq([true, false])
    end

    it "accepts only the minimum macOS version edits made by `brew audit --fix`" do
      without = ->(source) { source.sub("  depends_on macos: :ventura\n\n", "") }
      changes = [[original, updated.sub(":ventura", ":sonoma")], [without.call(original), updated],
                 [original, without.call(updated)]]
      expect(changes.map { |checkout, source| described_class.valid_bump?(checkout, source, version: "1.0.1,2") })
        .to eq([true, true, false])
    end

    it "rejects a minimum macOS version when the checkout does not state a minimum" do
      checkout = original.sub(":ventura", '"<= :ventura"')

      expect(described_class.valid_bump?(checkout, updated, version: "1.0.1,2")).to be(false)
    end

    it "accepts only the artifact case edits made by `brew audit --fix`" do
      changes = ["FOO.app", "Foo2.app"].map { |app| updated.sub("Foo.app", app) }
      changes << updated.sub('app "Foo.app"', 'app "Foo.app", target: "FOO.app"')
      expect(changes.map { |source| described_class.valid_bump?(original, source, version: "1.0.1,2") })
        .to eq([true, false, false])
    end

    it "accepts only the case edits of manual installers" do
      changes = %w[manual script].map do |type|
        source = updated.sub("app \"Foo.app", "installer #{type}: \"FOO.app")
        described_class.valid_bump?(original.sub("app \"", "installer #{type}: \""), source, version: "1.0.1,2")
      end
      expect(changes).to eq([true, false])
    end

    it "accepts only the stanza split made by a bump of one architecture" do
      split = original.sub("  version \"1.0,10\"\n", "").sub("a" * 64, "c" * 64).sub("  url", <<-RUBY.chomp)
  on_arm do
    version "1.0.1,2"
  end
  on_intel do
    version "1.0,10"
  end

  url
      RUBY
      changes = [split, split.sub("Foo.app", "Bar.app"), split.sub("1.0,10", "0.9,10"),
                 split.sub("  end\n", "    depends_on :macos\n  end\n"), split.sub("b" * 64, "d" * 64),
                 updated.sub("version ", 'version intel: "1.0,10", arm: ').sub("d" * 64, "b" * 64),
                 *["puts", "__END__", "\0", "\x04", "\x1A"].map { |text| "#{split}#{text}\n" }]
      expect(changes.map { |source| described_class.valid_bump?(original, source, version: "1.0.1,2") })
        .to eq([true, *[false] * 10])
    end

    it "accepts only the checksum move `brew style --fix` makes after splitting a cask" do
      checkout = <<~RUBY
        cask "foo" do
          # NOTE: comment
          version "1.0"
          sha256 "#{"b" * 64}"
        end
      RUBY
      split = <<~RUBY
        cask "foo" do
          sha256 arm:   "#{"c" * 64}",
                 intel: "#{"b" * 64}"

          # NOTE: comment
          on_arm do
            version "1.1"
          end
          on_intel do
            version "1.0"
          end
        end
      RUBY
      changes = [split, split.sub("\"#{"b" * 64}\"", ":no_check")]
      expect(changes.map { |source| described_class.valid_bump?(checkout, source, version: "1.1") })
        .to eq([true, false])
    end

    context "when `brew style --fix` merges architectures which converge on one version" do
      let(:checkout) do
        original.sub(/  version .*?\n\n/m, <<-RUBY)
  on_arm do
    version "1.0,10"
    sha256 "#{"a" * 64}"
  end
  on_intel do
    version "0.9,10"
    sha256 "#{"b" * 64}"
  end

        RUBY
      end

      it "accepts the merged stanzas" do
        expect(described_class.valid_bump?(checkout, updated, version: "1.0.1,2")).to be(true)
      end

      it "rejects reordered code" do
        changes = [hosts, hosts.reverse].map { |lines| updated.sub("  url", "#{lines.join}  url") }
        expect(changes.map do |source|
          described_class.valid_bump?(checkout.sub("  url", "#{hosts.join}  url"), source, version: "1.0.1,2")
        end).to eq([true, false])
      end

      it "rejects a version merged after the URL which uses it" do
        release = updated[/  version .*?\n\n/m].to_s
        source = updated.sub(release, "").sub("  name", "#{release}  name")
        expect(described_class.valid_bump?(checkout, source, version: "1.0.1,2")).to be(false)
      end

      it "rejects code hidden in the checksum of another architecture" do
        source = checkout.sub("1.0,10", "1.0.1,2")
        changes = ['system("id")', "`id`"].map { |code| source.sub("#{"a" * 64}\"", "#{"c" * 64}\", intel: #{code}") }
        expect(changes.map { |change| described_class.valid_bump?(checkout, change, version: "1.0.1,2") })
          .to eq([false, false])
      end

      it "rejects code hidden in a merged stanza" do
        changes = [updated.sub('"1.0.1,2"', '"1.0.1,2", puts'), updated.sub("intel:", "**puts, intel:")]
        expect(changes.map { |source| described_class.valid_bump?(checkout, source, version: "1.0.1,2") })
          .to eq([false, false])
      end
    end

    it "rejects reordered code when a minimum macOS version is added" do
      checkout = without_minimum.sub("  url", "#{hosts.join}  url")
      changes = [hosts, hosts.reverse].map { |lines| updated.sub("  url", "#{lines.join}  url") }
      expect(changes.map { |source| described_class.valid_bump?(checkout, source, version: "1.0.1,2") })
        .to eq([true, false])
    end

    it "rejects a checksum moved before the version it reads" do
      release = ["  version \"1.0\"\n", "  sha256 version ? \"#{"a" * 64}\" : :no_check\n"]
      checkout, source = [release, release.reverse].map { |stanzas| "cask \"foo\" do\n#{stanzas.join}end\n" }
      expect(described_class.valid_bump?(checkout.to_s, source.to_s.sub("1.0", "1.1"), version: "1.1")).to be(false)
    end

    it "rejects other stanzas moved out of architecture blocks" do
      url = original[/^  url .*\n/].to_s
      checkout = original.sub(url, "  on_arm do\n  #{url}  end\n  on_intel do\n  #{url}  end\n")
      expect(described_class.valid_bump?(checkout, updated, version: "1.0.1,2")).to be(false)
    end

    it "rejects a magic comment moved to where it has no effect" do
      comment = "# frozen_string_literal: true\n"
      changes = ["#{comment}#{updated}", updated.sub("  version", "  #{comment}  version")]
      expect(changes.map { |cask| described_class.valid_bump?("#{comment}#{original}", cask, version: "1.0.1,2") })
        .to eq([true, false])
    end

    context "with a comment after a heredoc" do
      let(:host) { "  host = <<~EOS\n    # brew.sh\n  EOS\n    # example.org\n" }

      it "rejects heredoc contents changed when a minimum macOS version is added" do
        hosts = [host, host.sub(/(  EOS\n)(.*\n)/, '\\2\\1'), host.sub("  EOS", "\n  EOS")]
        changes = hosts.map { |changed| updated.sub("  url", "#{changed}  url") }
        checkout = without_minimum.sub("  url", "#{host}  url")
        expect(changes.map { |source| described_class.valid_bump?(checkout, source, version: "1.0.1,2") })
          .to eq([true, false, false])
      end
    end

    it "accepts only valid checksums nested in another block when the version is split" do
      checkout = <<~RUBY
        cask "foo" do
          version "1.0"
          on_sonoma :or_older do
            sha256 arm: "#{"a" * 64}", intel: "#{"b" * 64}"
          end
        end
      RUBY
      split = checkout.sub("a" * 64, "c" * 64).sub("  version \"1.0\"\n", <<-RUBY)
  on_arm do
    version "1.1"
  end
  on_intel do
    version "1.0"
  end
      RUBY
      changes = [split, split.sub("c" * 64, "c" * 63)]
      expect(changes.map { |source| described_class.valid_bump?(checkout, source, version: "1.1") })
        .to eq([true, false])
    end

    it "accepts the order `brew style --fix` gives an added minimum macOS version" do
      checkout = original.sub("macos: :ventura", "maximum_macos: :sequoia")
      source = updated.sub("macos: :ventura", "macos: :ventura\n  depends_on maximum_macos: :sequoia")
      expect(described_class.valid_bump?(checkout, source, version: "1.0.1,2")).to be(true)
    end
  end

  describe "#replace_first_stanza_value" do
    it "replaces the first matching stanza argument" do
      cask_ast.replace_first_stanza_value(:url, "https://brew.sh/foo-2.0.dmg")

      expect(cask_ast.process).to include('url "https://brew.sh/foo-2.0.dmg"')
    end
  end

  describe "#replace_stanza_value" do
    it "replaces matching stanza arguments" do
      cask_ast.replace_stanza_value(:version, "1.0", "2.0")
      cask_ast.replace_stanza_value(:sha256, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                                    "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
      cask_ast.replace_stanza_value(:sha256, :no_check,
                                    "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc")

      expect(cask_ast.process).to eq <<~RUBY
        cask "foo" do
          version "2.0"
          sha256 "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

          url "https://brew.sh/foo-\#{version}.dmg"
          name "Foo"

          on_arm do
            version "1.1"
            sha256 "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
          end
        end
      RUBY
    end

    it "replaces matching hash argument values", :aggregate_failures do
      cask_ast = described_class.new <<~RUBY
        cask "foo" do
          version "1.0"
          sha256 arm:   "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                 intel: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
          url "https://brew.sh/foo.dmg"
        end
      RUBY

      expect(
        cask_ast.replace_stanza_value(:sha256, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                                      "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"),
      ).to eq(1)
      expect(cask_ast.process).to eq <<~RUBY
        cask "foo" do
          version "1.0"
          sha256 arm:   "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc",
                 intel: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
          url "https://brew.sh/foo.dmg"
        end
      RUBY
    end

    it "replaces matching stanza arguments only inside on_arm blocks", :aggregate_failures do
      cask_ast = described_class.new <<~RUBY
        cask "foo" do
          on_arm do
            version "1.0"
          end
          on_intel do
            version "1.0"
          end
        end
      RUBY

      expect(cask_ast.replace_stanza_value(:version, "1.0", "2.0", within: :on_arm)).to eq(1)
      expect(cask_ast.process).to eq <<~RUBY
        cask "foo" do
          on_arm do
            version "2.0"
          end
          on_intel do
            version "1.0"
          end
        end
      RUBY
    end

    it "replaces matching stanza arguments only inside on_intel blocks", :aggregate_failures do
      cask_ast = described_class.new <<~RUBY
        cask "foo" do
          on_arm do
            version "1.0"
          end
          on_intel do
            version "1.0"
          end
        end
      RUBY

      expect(cask_ast.replace_stanza_value(:version, "1.0", "2.0", within: :on_intel)).to eq(1)
      expect(cask_ast.process).to eq <<~RUBY
        cask "foo" do
          on_arm do
            version "1.0"
          end
          on_intel do
            version "2.0"
          end
        end
      RUBY
    end

    it "keeps replacing all matching stanza arguments without a scope", :aggregate_failures do
      cask_ast = described_class.new <<~RUBY
        cask "foo" do
          on_arm do
            version "1.0"
          end
          on_intel do
            version "1.0"
          end
        end
      RUBY

      expect(cask_ast.replace_stanza_value(:version, "1.0", "2.0")).to eq(2)
      expect(cask_ast.process).to eq <<~RUBY
        cask "foo" do
          on_arm do
            version "2.0"
          end
          on_intel do
            version "2.0"
          end
        end
      RUBY
    end

    it "replaces matching stanza values within an on-system block", :aggregate_failures do
      cask_ast = described_class.new <<~RUBY
        cask "foo" do
          on_arm do
            version "1.0"
            sha256 "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
          end

          on_intel do
            version "1.0"
            sha256 "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
          end

          url "https://brew.sh/foo.dmg"
        end
      RUBY

      expect(cask_ast.replace_stanza_value(:version, "1.0", "2.0", within: :on_arm)).to eq(1)
      expect(
        cask_ast.replace_stanza_value(:sha256, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                                      "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
                                      within: :on_arm),
      ).to eq(1)
      expect(cask_ast.process).to eq <<~RUBY
        cask "foo" do
          on_arm do
            version "2.0"
            sha256 "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
          end

          on_intel do
            version "1.0"
            sha256 "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
          end

          url "https://brew.sh/foo.dmg"
        end
      RUBY
    end
  end

  describe "#update_depends_on_macos_minimum!" do
    def cask_with(stanzas)
      described_class.new <<~RUBY
        cask "foo" do
          version "1.0"
          sha256 :no_check

          url "https://brew.sh/foo.dmg"
          name "Foo"
          homepage "https://brew.sh/"
        #{stanzas}
          app "Foo.app"
        end
      RUBY
    end

    it "sets the minimum version of an existing stanza" do
      cask_ast = cask_with("  depends_on macos: :ventura\n")
      cask_ast.update_depends_on_macos_minimum!(:sequoia)

      expect(cask_ast.process).to include("depends_on macos: :sequoia")
    end

    it "replaces the deprecated string comparison format" do
      cask_ast = cask_with("  depends_on macos: \">= :ventura\"\n")
      cask_ast.update_depends_on_macos_minimum!(:sequoia)

      expect(cask_ast.process).to include("depends_on macos: :sequoia")
    end

    it "gives a bare macOS dependency a minimum version" do
      cask_ast = cask_with("  depends_on :macos\n")
      cask_ast.update_depends_on_macos_minimum!(:sequoia)

      expect(cask_ast.process).to include("depends_on macos: :sequoia")
    end

    it "adds a stanza when the cask has no macOS dependency" do
      cask_ast = cask_with("")
      cask_ast.update_depends_on_macos_minimum!(:sequoia)

      expect(cask_ast.process).to include(<<~RUBY)
        homepage "https://brew.sh/"

          depends_on macos: :sequoia

          app "Foo.app"
      RUBY
    end

    it "keeps a new stanza grouped with an existing `depends_on`" do
      cask_ast = cask_with("  depends_on arch: :arm64\n")
      cask_ast.update_depends_on_macos_minimum!(:sequoia)

      expect(cask_ast.process).to include(<<~RUBY)
        depends_on arch: :arm64
          depends_on macos: :sequoia
      RUBY
    end

    it "returns false when the stanza states a maximum version" do
      cask_ast = cask_with("  depends_on macos: \"<= :ventura\"\n")

      expect(cask_ast.update_depends_on_macos_minimum!(:sequoia)).to be(false)
    end

    it "returns false when the stanza lists exact versions" do
      cask_ast = cask_with("  depends_on macos: [:ventura, :sonoma]\n")

      expect(cask_ast.update_depends_on_macos_minimum!(:sequoia)).to be(false)
    end

    it "returns false when the dependency is nested in an `on_system` block" do
      cask_ast = described_class.new <<~RUBY
        cask "foo" do
          url "https://brew.sh/foo.dmg"

          on_arm do
            depends_on macos: :ventura
          end

          app "Foo.app"
        end
      RUBY

      expect(cask_ast.update_depends_on_macos_minimum!(:sequoia)).to be(false)
    end

    it "returns false without a stanza to insert before" do
      expect(cask_ast.update_depends_on_macos_minimum!(:sequoia)).to be(false)
    end
  end

  describe "#depends_on_macos?" do
    it "detects casks with a macOS dependency" do
      cask_ast = described_class.new <<~RUBY
        cask "foo" do
          version "1.0"
          sha256 :no_check
          url "https://brew.sh/foo.dmg"
          depends_on macos: ">= :ventura"
        end
      RUBY

      expect(cask_ast.depends_on_macos?).to be(true)
    end

    it "returns false without a macOS dependency" do
      expect(cask_ast.depends_on_macos?).to be(false)
    end
  end

  describe "#stanza_values" do
    it "excludes stanzas for another architecture" do
      versions = [:arm, :intel].map do |arch|
        Homebrew::SimulateSystem.with(arch:) { cask_ast.stanza_values(:version) }
      end
      expect(versions).to eq([["1.0", "1.1"], ["1.0"]])
    end

    it "excludes stanzas for other operating systems" do
      cask_ast = described_class.new <<~RUBY
        cask "foo" do
          on_macos do
            on_ventura :or_older do
              on_big_sur :or_older do
                version "1.0"
              end
              on_ventura do
                version "2.0"
              end
            end
            on_sonoma :or_newer do
              on_arm do
                version "3.0"
              end
              on_intel do
                version "3.1"
              end
            end
          end
          on_linux do
            version "4.0"
          end
        end
      RUBY

      versions = [:big_sur, :ventura, :sequoia, :linux].map do |os|
        Homebrew::SimulateSystem.with(os:, arch: :arm) { cask_ast.stanza_values(:version) }
      end
      expect(versions).to eq([["1.0"], ["2.0"], ["3.0"], ["4.0"]])
    end

    it "handles macOS versions that Homebrew no longer supports" do
      cask_ast = described_class.new <<~RUBY
        cask "foo" do
          on_high_sierra :or_older do
            version "1.0"
          end
          on_mojave do
            version "2.0"
          end
          on_catalina :or_newer do
            version "3.0"
          end
        end
      RUBY

      versions = [:sequoia, :linux].map do |os|
        Homebrew::SimulateSystem.with(os:) { cask_ast.stanza_values(:version) }
      end
      expect(versions).to eq([["3.0"], []])
    end

    it "excludes stanzas in conditionals for other systems" do
      cask_ast = described_class.new <<~RUBY
        cask "foo" do
          if MacOS.release <= :yosemite
            version "1.0"
          elsif MacOS.version == :big_sur
            version "2.0"
          elsif MacOS.version >= :sequoia
            version "3.0"
          elsif Hardware::CPU.intel?
            version "4.0"
          else
            version "5.0"
          end
        end
      RUBY

      systems = [[:big_sur, :arm], [:sequoia, :arm], [:sonoma, :intel], [:sonoma, :arm]]
      versions = systems.map do |os, arch|
        Homebrew::SimulateSystem.with(os:, arch:) { cask_ast.stanza_values(:version) }
      end
      expect(versions).to eq([["2.0"], ["3.0"], ["4.0"], ["5.0"]])
    end

    it "includes stanzas in every branch of other conditionals" do
      cask_ast = described_class.new <<~RUBY
        cask "foo" do
          if File.exist?("/foo")
            version "1.0"
          else
            version "2.0"
          end
        end
      RUBY

      expect(cask_ast.stanza_values(:version)).to eq(["1.0", "2.0"])
    end
  end

  describe "#remove_stanzas" do
    it "removes the stanzas and the blocks that only contain them" do
      cask_ast = described_class.new <<~RUBY
        cask "foo" do
          version "1.0"

          deprecate! date: "2026-01-01", because: :discontinued
          disable! date:             "2027-01-01",
                   because:          :discontinued,
                   replacement_cask: "bar"

          on_intel do
            deprecate! date: "2026-01-01", because: :unmaintained
            disable! date: "2027-01-01", because: :unmaintained
          end
          on_arm do
            disable! date: "2027-01-01", because: :unmaintained

            depends_on macos: :sonoma
          end

          app "Foo.app"
        end
      RUBY
      cask_ast.remove_stanzas(:deprecate!, :disable!)

      expect(cask_ast.process).to eq <<~RUBY
        cask "foo" do
          version "1.0"

          on_arm do
            depends_on macos: :sonoma
          end

          app "Foo.app"
        end
      RUBY
    end
  end
end
