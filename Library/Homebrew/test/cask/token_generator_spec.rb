# typed: strict
# frozen_string_literal: true

require "cask/token_generator"

RSpec.describe Cask::TokenGenerator do
  describe "::generate" do
    it "generates a token from a simple app name" do
      expect(described_class.generate("Example App.app")).to eq "example"
    end

    it "removes platform designations" do
      expect(described_class.generate("Software for Mac.app")).to eq "software"
    end

    it "removes release qualifiers" do
      expect(described_class.generate("Software Beta.app")).to eq "software"
    end

    it "keeps a trailing term joined to the name" do
      expect(described_class.generate("WhatsApp.app")).to eq "whatsapp"
    end

    it "keeps digits that may be part of the name" do
      expect(described_class.generate("iTerm2.app")).to eq "iterm2"
    end

    it "keeps the hyphen before a digit" do
      expect(described_class.generate("Physics 101.app")).to eq "physics-101"
    end

    it "removes trailing hardware designations" do
      expect(described_class.generate("Software ARM64.app")).to eq "software"
    end

    it "hyphenates multi-word names" do
      expect(described_class.generate("Fancy Word Processor")).to eq "fancy-word-processor"
    end

    it "spells out symbols" do
      expect(described_class.generate("Notes+")).to eq "notes-plus"
    end

    it "converts underscores to hyphens" do
      expect(described_class.generate("Fancy_Word")).to eq "fancy-word"
    end

    it "converts middots to hyphens" do
      expect(described_class.generate("Foo·Bar")).to eq "foo-bar"
    end

    it "reads the English name from a strings file that starts with a byte order mark" do
      app = mktmpdir/"Café.app"
      strings_file = app/"Contents/Resources/en.lproj/InfoPlist.strings"
      strings_file.dirname.mkpath
      strings_file.binwrite(%Q(\uFEFFCFBundleName = "Coffee Shop";\n).encode(Encoding::UTF_16LE))

      expect(described_class.generate(app.to_s)).to eq "coffee-shop"
    end

    it "ignores a strings file that is not UTF-16 text" do
      app = mktmpdir/"Café.app"
      strings_file = app/"Contents/Resources/en.lproj/InfoPlist.strings"
      strings_file.dirname.mkpath
      strings_file.binwrite("bplist00\xD1")

      expect(described_class.generate(app.to_s)).to eq "cafe"
    end

    it "decomposes accented letters to ASCII" do
      expect(described_class.generate("Café Crème.app")).to eq "cafe-creme"
    end

    context "with an app bundle whose name on disk is not ASCII" do
      sig { returns(Pathname) }
      let(:app) { mktmpdir/"カフェ.app" }

      sig { params(strings: T::Hash[String, String]).void }
      def stub_info_plist(strings)
        info_plist = app/"Contents/Info.plist"
        info_plist.dirname.mkpath
        FileUtils.touch info_plist
        allow(described_class).to receive(:system_command)
          .and_return(instance_double(SystemCommand::Result, success?: false))
        strings.each do |key, value|
          allow(described_class).to receive(:system_command)
            .with("/usr/libexec/PlistBuddy", args: ["-c", "Print #{key}", info_plist], print_stderr: false)
            .and_return(instance_double(SystemCommand::Result, success?: true, stdout: "#{value}\n"))
        end
      end

      it "prefers the bundle's display name" do
        stub_info_plist("CFBundleDisplayName" => "Coffee Shop", "CFBundleExecutable" => "coffee")

        expect(described_class.generate(app.to_s)).to eq "coffee-shop"
      end

      it "skips bundle names that are not ASCII" do
        stub_info_plist("CFBundleDisplayName" => "カフェ", "CFBundleExecutable" => "CoffeeShop")

        expect(described_class.generate(app.to_s)).to eq "coffeeshop"
      end

      test_each(%w[en.lproj English.lproj]) do |localisation|
        it "reads the English name from #{localisation} when the property list has none" do
          strings_file = app/"Contents/Resources"/localisation/"InfoPlist.strings"
          strings_file.dirname.mkpath
          strings_file.binwrite(%Q(/* Localised */\nCFBundleDisplayName = "Coffee Shop";\n).encode(Encoding::UTF_16LE))

          expect(described_class.generate(app.to_s)).to eq "coffee-shop"
        end
      end

      it "falls back to the name on disk when the bundle has no English name" do
        app = mktmpdir/"Café Crème.app"
        app.mkpath

        expect(described_class.generate(app.to_s)).to eq "cafe-creme"
      end
    end
  end

  describe "::warnings" do
    it "warns about digits in tokens" do
      expect(described_class.warnings("app2")).not_to be_empty
    end

    it "does not warn about digits in an @ suffix" do
      expect(described_class.warnings("app@7")).to be_empty
    end
  end
end
