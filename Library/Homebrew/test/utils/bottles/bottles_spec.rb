# typed: strict
# frozen_string_literal: true

require "utils/bottles"

RSpec.describe Utils::Bottles do
  describe ".without_bottle_stanza" do
    it "removes the formula's nested bottle block and preserves embedded patch data" do
      source = <<~RUBY
        class Foo < Formula
          desc "Café"

          bottle do
            if OS.mac?
              rebuild 1
            end
          end

          patch :DATA
        end
        __END__
          bottle do
          end
      RUBY
      expect(described_class.without_bottle_stanza(source, "Foo")).to eq(<<~RUBY)
        class Foo < Formula
          desc "Café"

          patch :DATA
        end
        __END__
          bottle do
          end
      RUBY
    end

    it "preserves a neighbouring heredoc inside the bottle block's source range" do
      source = <<~RUBY
        class Foo < Formula
          desc <<~TEXT; bottle do
            Café description
          TEXT
            rebuild 1
          end
          homepage "https://example.com"
        end
      RUBY
      expect(described_class.without_bottle_stanza(source, "Foo")).to eq(<<~RUBY)
        class Foo < Formula
          desc <<~TEXT
            Café description
          TEXT
          homepage "https://example.com"
        end
      RUBY
    end

    it "removes bottle declarations from the formula class and its reopenings only" do
      source = <<~RUBY
        class Other; bottle :unneeded; end
        class Foo < Formula; bottle :unneeded; end
        class Other::Foo; bottle :unneeded; end
        class Foo
          bottle do
            rebuild 1
          end
        end
      RUBY
      expect(described_class.without_bottle_stanza(source, "Foo")).to eq(<<~RUBY)
        class Other; bottle :unneeded; end
        class Foo < Formula; end
        class Other::Foo; bottle :unneeded; end
        class Foo
        end
      RUBY
    end

    it "removes a bottle declaration from a class body with an implicit rescue" do
      source = <<~RUBY
        class Foo < Formula
          bottle :unneeded
        rescue LoadError
          desc "Fallback"
        end
      RUBY
      expect(described_class.without_bottle_stanza(source, "Foo")).to eq(source.sub("  bottle :unneeded\n", ""))
    end

    it "removes a bottle declaration with its rescue modifier and preserves unrelated rescue expressions" do
      source = <<~RUBY
        class Foo < Formula
          bottle do
            rebuild 1
          end rescue nil
          bottle(:unneeded) rescue warn("Fallback") rescue nil; desc "Foo"
          detect_platform rescue bottle(:unneeded)
          configure rescue warn("Keep this")
        end
      RUBY
      expect(described_class.without_bottle_stanza(source, "Foo")).to eq(<<~RUBY)
        class Foo < Formula
          desc "Foo"
          detect_platform rescue nil
          configure rescue warn("Keep this")
        end
      RUBY
    end

    it "removes bottle declarations inside rescue and ensure clauses and preserves the exception lists" do
      source = <<~RUBY
        class Foo < Formula
          begin
            desc "Foo"
          rescue LoadError, bottle(:unneeded)
            bottle :unneeded
          rescue bottle(:unneeded)
            bottle :unneeded
          ensure
            bottle :unneeded
          end
        end
      RUBY
      expect(described_class.without_bottle_stanza(source, "Foo")).to eq(source.gsub("    bottle :unneeded\n", ""))
    end

    it "removes bottle declarations in loop bodies and preserves the loop inputs" do
      source = <<~RUBY
        class Foo < Formula
          for _ in bottle(:unneeded)
            bottle do
              rebuild 1
            end
          end
          while bottle(:unneeded)
            bottle :unneeded
          end
          until bottle(:unneeded)
            bottle :unneeded
          end
        end
      RUBY
      expect(described_class.without_bottle_stanza(source, "Foo")).to eq(<<~RUBY)
        class Foo < Formula
          for _ in bottle(:unneeded)
          end
          while bottle(:unneeded)
          end
          until bottle(:unneeded)
          end
        end
      RUBY
    end

    test_each(%w[&& ||]) do |operator|
      it "removes bottle declarations on the right of #{operator}" do
        source = <<~RUBY
          class Foo < Formula
            OS.mac? #{operator} begin
              bottle do
                rebuild 1
              end
            end
            bottle(:unneeded) #{operator} bottle(:unneeded)
            OS.mac? #{operator} (bottle(:unneeded))
          end
        RUBY
        expect(described_class.without_bottle_stanza(source, "Foo")).to eq(<<~RUBY)
          class Foo < Formula
            OS.mac? #{operator} begin
            end
            bottle(:unneeded) #{operator} nil
            OS.mac? #{operator} (nil)
          end
        RUBY
      end
    end

    it "replaces bottle declarations in either ternary operand with nil" do
      source = <<~RUBY
        class Foo < Formula
          OS.mac? ? desc("Foo") : bottle { rebuild 1 }
          bottle(:unneeded) ? bottle(:unneeded) :
                              OS.mac? ? desc("Mac") : bottle(:unneeded) # fallback
        end
      RUBY
      expect(described_class.without_bottle_stanza(source, "Foo")).to eq(<<~RUBY)
        class Foo < Formula
          OS.mac? ? desc("Foo") : nil
          bottle(:unneeded) ? nil :
                              OS.mac? ? desc("Mac") : nil # fallback
        end
      RUBY
    end

    it "keeps if, elsif and unless predicates while removing declarations in their branches" do
      source = <<~RUBY
        class Foo < Formula
          if bottle(:unneeded); desc "Foo"; end
          unless bottle(:unneeded)
            bottle :unneeded
          else
            if OS.mac?
              bottle :unneeded
            elsif bottle(:unneeded)
              bottle :unneeded
            else
              bottle :unneeded
            end
          end
        end
      RUBY
      expect(described_class.without_bottle_stanza(source, "Foo"))
        .to eq(source.lines.reject { |line| line.strip == "bottle :unneeded" }.join)
    end

    it "removes bottle declarations in pattern-matching branches and preserves nested scopes" do
      source = <<~RUBY
        class Foo < Formula
          case RUBY_PLATFORM
          in /darwin/
            bottle do
              rebuild 1
            end
          in /linux/ if bottle(:unneeded)
            resource "bar" do
              bottle :unneeded
            end
          end
        end
      RUBY
      expect(described_class.without_bottle_stanza(source, "Foo"))
        .to eq(source.sub("    bottle do\n      rebuild 1\n    end\n", ""))
    end

    it "removes platform-specific bottle declarations and keeps calls in methods" do
      source = <<~RUBY
        class Foo < Formula
          on_macos do
            bottle do
              rebuild 1
            end
          end

          def install
            bottle :unneeded
          end
        end
      RUBY
      expect(described_class.without_bottle_stanza(source, "Foo")).to eq(<<~RUBY)
        class Foo < Formula
          on_macos do
          end

          def install
            bottle :unneeded
          end
        end
      RUBY
    end
  end

  describe ".formula_from_bottle_metadata" do
    sig { returns(Pathname) }
    let(:path) { CoreTap.instance.new_formula_path("metadata-test") }

    before do
      path.dirname.mkpath
      path.write <<~RUBY
        class MetadataTest < Formula
          url "https://example.com/metadata-test-1.0.tar.gz"
        end
      RUBY
    end

    test_each([[false, "relative"], [true, "absolute"]]) do |absolute, path_type|
      it "loads a named installed formula from its #{path_type} path" do
        metadata_path = absolute ? path : path.relative_path_from(HOMEBREW_REPOSITORY)

        expect(described_class.formula_from_bottle_metadata("metadata-test", metadata_path.to_s).full_name)
          .to eq("metadata-test")
      end
    end

    it "rejects a different tap identity even when both taps share a checkout" do
      alias_tap = Tap.fetch("homebrew", "foo")
      alias_tap.path.make_symlink(CoreTap.instance.path)
      alias_path = alias_tap.path/path.relative_path_from(CoreTap.instance.path)

      expect { described_class.formula_from_bottle_metadata("metadata-test", alias_path.to_s) }
        .to raise_error(UsageError, /installed tap formula/)
    end

    it "rejects a tap formula that is removed before it is loaded" do
      allow(Formulary).to receive(:from_path).with(path).and_raise(Errno::ENOENT)

      expect { described_class.formula_from_bottle_metadata("metadata-test", path.to_s) }
        .to raise_error(UsageError, /Bottle metadata for metadata-test must reference its installed tap formula/)
    end
  end

  describe ".file_outdated?" do
    sig { returns(Formula) }
    let(:f) { formula("foo", url: "https://brew.sh/foo-1.0.tar.gz") }

    before do
      bottle = instance_double(Bottle, tag: Utils::Bottles::Tag.from_symbol(:arm64_sequoia), rebuild: 1)
      allow(f).to receive(:bottle).and_return(bottle)
    end

    test_each_hash({
      "the formula's current bottle"  => ["foo--1.0.arm64_sequoia.bottle.1.tar.gz", false],
      "a bottle for another tag"      => ["foo--1.0.arm64_sonoma.bottle.1.tar.gz", true],
      "a bottle with another rebuild" => ["foo--1.0.arm64_sequoia.bottle.tar.gz", true],
      "a file that is not a bottle"   => ["foo--1.0.tar.gz", false],
    }) do |description, (filename, outdated)|
      it "is #{outdated} for #{description}" do
        expect(described_class.file_outdated?(f, HOMEBREW_CACHE/filename)).to be(outdated)
      end
    end

    it "is false when the formula has no bottle" do
      allow(f).to receive(:bottle).and_return(nil)

      expect(described_class.file_outdated?(f, HOMEBREW_CACHE/"foo--1.0.arm64_sonoma.bottle.1.tar.gz")).to be(false)
    end

    it "checks the bottle that a cache symlink points to" do
      symlink = HOMEBREW_CACHE/"foo--1.0"
      symlink.make_symlink("downloads/0123abcd--foo--1.0.arm64_sonoma.bottle.1.tar.gz")

      expect(described_class.file_outdated?(f, symlink)).to be(true)
    end
  end

  describe "#tag", :needs_macos do
    it "returns :big_sur or :arm64_big_sur on Big Sur", :aggregate_failures do
      allow(MacOS).to receive(:version).and_return(MacOSVersion.new("11.0"))
      if Hardware::CPU.intel?
        expect(described_class.tag).to eq(:big_sur)
      else
        expect(described_class.tag).to eq(:arm64_big_sur)
      end
    end
  end

  describe ".extname_tag_rebuild" do
    it "returns an empty rebuild for bottles without rebuilds" do
      expect(described_class.extname_tag_rebuild("gh--2.93.0.arm64_sonoma.bottle.tar.gz"))
        .to eq([".arm64_sonoma.bottle.tar.gz", "arm64_sonoma", ""])
    end
  end

  describe ".load_tab" do
    context "when tab_attributes and tabfile are missing" do
      before do
        # setup a testball1
        dep_name = "testball1"
        dep_path = CoreTap.instance.new_formula_path(dep_name)
        dep_path.write <<~RUBY
          class #{Formulary.class_s(dep_name)} < Formula
            url "testball1"
            version "0.1"
          end
        RUBY

        # setup a testball2, that depends on testball1
        formula_name = "testball2"
        formula_path = CoreTap.instance.new_formula_path(formula_name)
        formula_path.write <<~RUBY
          class #{Formulary.class_s(formula_name)} < Formula
            url "testball2"
            version "0.1"
            depends_on "testball1"
          end
        RUBY
      end

      it "uses declared runtime dependencies without scanning the unrelocated keg", :aggregate_failures do
        formula = Formula["testball2"]
        formula.bin.mkpath
        expect(LinkageChecker).not_to receive(:new)

        runtime_dependencies = described_class.load_tab(formula).runtime_dependencies

        expect(runtime_dependencies).to contain_exactly(a_hash_including("full_name" => "testball1"))
      end
    end

    # The `sh.brew.tab` manifest annotation is fetched without a checksum, so the build prefix
    # must be derived from trusted sources rather than taken from the annotation.
    context "when the manifest annotation supplies a built_prefix" do
      before do
        path = CoreTap.instance.new_formula_path("testball1")
        path.write <<~RUBY
          class #{Formulary.class_s("testball1")} < Formula
            url "testball1"
            version "0.1"
          end
        RUBY
        Formula["testball1"].prefix.mkpath
        # An arm64 macOS tag has a padded prefix on every host, unlike the running tag.
        allow(described_class).to receive(:tag)
          .and_return(Utils::Bottles::Tag.new(system: :tahoe, arch: :arm64))
      end

      it "derives a pinned-cellar prefix from the formula rather than the annotation" do
        formula = Formula["testball1"]
        allow(formula.bottle_specification).to receive(:tag_to_cellar).and_return("/custom/prefix/Cellar")
        allow(formula).to receive(:bottle_tab_attributes).and_return(
          "built_on" => { "os" => HOMEBREW_SYSTEM }, "built_prefix" => "/usr", "padded_prefix" => false,
        )

        expect(described_class.load_tab(formula).built_prefix).to eq("/custom/prefix")
      end

      it "clears the prefix for a relocatable bottle" do
        formula = Formula["testball1"]
        allow(formula.bottle_specification).to receive(:tag_to_cellar).and_return(:any_skip_relocation)
        allow(formula).to receive(:bottle_tab_attributes).and_return(
          "built_on" => { "os" => HOMEBREW_SYSTEM }, "built_prefix" => "/usr", "padded_prefix" => false,
        )

        expect(described_class.load_tab(formula).built_prefix).to be_nil
      end

      it "substitutes this tag's padded prefix for a padded bottle" do
        formula = Formula["testball1"]
        padded = Utils::Bottles::Tag.new(system: :tahoe, arch: :arm64).padded_prefix
        allow(formula).to receive(:bottle_tab_attributes).and_return(
          "built_on" => { "os" => HOMEBREW_SYSTEM }, "built_prefix" => padded, "padded_prefix" => true,
        )

        expect(described_class.load_tab(formula).built_prefix).to eq(padded)
      end

      it "substitutes the local prefix even when a padded bottle supplies a forged one" do
        formula = Formula["testball1"]
        padded = Utils::Bottles::Tag.new(system: :tahoe, arch: :arm64).padded_prefix
        allow(formula).to receive(:bottle_tab_attributes).and_return(
          "built_on" => { "os" => HOMEBREW_SYSTEM }, "built_prefix" => "/usr", "padded_prefix" => true,
        )

        expect(described_class.load_tab(formula).built_prefix).to eq(padded)
      end
    end
  end
end
