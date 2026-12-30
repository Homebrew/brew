# typed: true
# frozen_string_literal: true

require "bundle"
require "bundle/remover"

RSpec.describe Homebrew::Bundle::Remover do
  subject(:remover) { described_class }

  let(:name) { "foo" }

  before { allow(Formulary).to receive(:factory).with(name).and_raise(FormulaUnavailableError.new(name)) }

  it "raises no errors when requested" do
    expect { remover.possible_names(name, raise_error: false) }.not_to raise_error
  end

  describe ".remove" do
    let(:brewfile) { Tempfile.new("Brewfile") }

    after { brewfile.close! }

    it "preserves neighbouring statements when removing entries on shared lines" do
      brewfile.write(<<~RUBY)
        brew "foo"; brew "bar"
        brew "baz"; brew "foo"; brew "foo"
        brew "foo", postinstall: <<~SH; brew "qux"
          echo foo
        SH
      RUBY
      brewfile.rewind

      remover.remove("foo", type: :none, global: false, file: brewfile.path)

      expect(File.read(brewfile.path)).to eq(<<~RUBY)
        brew "bar"
        brew "baz"
        brew "qux"
      RUBY
    end

    it "removes a dedented interpolation between two retained heredocs" do
      brewfile.write(<<~'RUBY')
        brew "bar", postinstall: <<'B'; brew "foo", postinstall: <<~F; brew "qux", postinstall: <<'Q'
        keep this
        B
          #{1}
        F
        Q
      RUBY
      brewfile.rewind

      remover.remove("foo", type: :none, global: false, file: brewfile.path)

      expect(File.read(brewfile.path)).to eq(<<~RUBY)
        brew "bar", postinstall: <<'B'; brew "qux", postinstall: <<'Q'
        keep this
        B
        Q
      RUBY
    end

    it "removes overlapping entries without consuming the following entry" do
      brewfile.write(<<~RUBY)
        brew "foo", postinstall: <<~SH; brew "qux", args: [
          echo hi
        SH
          "x"
        ]
        brew "bar"
      RUBY
      brewfile.rewind

      remover.remove("foo", "qux", type: :none, global: false, file: brewfile.path)

      expect(File.read(brewfile.path)).to eq(%Q(brew "bar"\n))
    end

    it "keeps a neighbouring entry's heredoc inside a removed multiline call" do
      brewfile.write(<<~RUBY)
        brew "bar", postinstall: <<~SH; brew("foo",
          echo done
        SH
          args: ["x"])
        brew "baz"
      RUBY
      brewfile.rewind

      remover.remove("foo", type: :none, global: false, file: brewfile.path)

      expect(File.read(brewfile.path)).to eq(<<~RUBY)
        brew "bar", postinstall: <<~SH
          echo done
        SH
        brew "baz"
      RUBY
    end

    it "removes postfix conditions with their entry and keeps shared conditions" do
      ENV["INSTALL_FOO"] = "1"
      brewfile.write(<<~RUBY)
        brew "foo" if ENV.fetch("INSTALL_FOO") == "1"
        brew "foo" unless false
        if ENV.fetch("INSTALL_FOO") == "1"
          brew "bar"
          brew "foo"
        end
      RUBY
      brewfile.rewind

      remover.remove("foo", type: :none, global: false, file: brewfile.path)

      expect(File.read(brewfile.path)).to eq(<<~RUBY)
        if ENV.fetch("INSTALL_FOO") == "1"
          brew "bar"
        end
      RUBY
    end

    it "removes nested heredoc bodies only once" do
      brewfile.write(<<~'RUBY')
        brew "foo", postinstall: <<~OUTER
          #{<<~INNER}
            nested
          INNER
        OUTER
        brew "bar"
      RUBY
      brewfile.rewind

      remover.remove("foo", type: :none, global: false, file: brewfile.path)

      expect(File.read(brewfile.path)).to eq(%Q(brew "bar"\n))
    end

    it "preserves an enclosing expression that continues after a neighbouring heredoc" do
      brewfile.write(<<~RUBY)
        brew "bar", postinstall: <<~SH; names = [brew("foo",
          echo done
        SH
          args: []), "baz"]
        brew names.last
      RUBY
      brewfile.rewind

      remover.remove("foo", type: :none, global: false, file: brewfile.path)

      expect(Homebrew::Bundle::Brewfile.read(file: brewfile.path).entries.map(&:name)).to eq(["bar", "baz"])
    end

    it "removes entries with their trailing comments and preserves unrelated comments and arguments" do
      brewfile.write(<<~RUBY)
        # brew "foo"
        brew "foo" # needed for work
          brew("foo"); # also removed
        brew "bar", args: ["with", "foo"]; brew "foo" # only for foo
        brew "foo"; brew "baz" # keep for baz
      RUBY
      brewfile.rewind

      remover.remove("foo", type: :none, global: false, file: brewfile.path)

      expect(File.read(brewfile.path)).to eq(<<~RUBY)
        # brew "foo"
        brew "bar", args: ["with", "foo"]
        brew "baz" # keep for baz
      RUBY
    end

    it "removes entries that Ruby parses as calls rather than lines that look like them" do
      brewfile.write(<<~RUBY)
        notes = <<~TEXT
          brew "foo"
        TEXT
        brew 'foo'
        brew "bar"
      RUBY
      brewfile.rewind

      remover.remove("foo", type: :none, global: false, file: brewfile.path)

      expect(File.read(brewfile.path)).to eq(<<~RUBY)
        notes = <<~TEXT
          brew "foo"
        TEXT
        brew "bar"
      RUBY
    end

    it "removes every line of entries that span multiple lines" do
      brewfile.write(<<~RUBY)
        brew "foo",
             postinstall: <<~SH
               echo foo
             SH
        brew "qux", postinstall: <<~`SH`
          echo qux
        SH
        tap "user/repository", trusted: {
          formula: "formula",
          casks:   ["cask"],
        }
        brew "baz"
      RUBY
      brewfile.rewind

      remover.remove("foo", "qux", "user/repository", type: :none, global: false, file: brewfile.path)

      expect(File.read(brewfile.path)).to eq(<<~RUBY)
        brew "baz"
      RUBY
    end

    it "keeps entries after one that divides a local variable" do
      brewfile.write(<<~RUBY)
        value = 4
        brew "foo", postinstall: (value /2).to_s
        brew "bar"
        # /).to_s
      RUBY
      brewfile.rewind

      remover.remove("foo", type: :none, global: false, file: brewfile.path)

      expect(File.read(brewfile.path)).to eq(<<~RUBY)
        value = 4
        brew "bar"
        # /).to_s
      RUBY
    end

    it "keeps the entry after an endless method whose entry is removed" do
      brewfile.write(<<~RUBY)
        def tools = brew("foo")
        brew "bar"
      RUBY
      brewfile.rewind

      remover.remove("foo", type: :none, global: false, file: brewfile.path)

      expect(File.read(brewfile.path)).to eq(<<~RUBY)
        def tools = nil
        brew "bar"
      RUBY
    end

    it "only removes entries matching the specified type" do
      brewfile.write(<<~RUBY)
        # cask "foo"
        brew "foo"
        cask "foo"
      RUBY
      brewfile.rewind

      remover.remove("foo", type: :cask, global: false, file: brewfile.path)

      expect(File.read(brewfile.path)).to eq(<<~RUBY)
        # cask "foo"
        brew "foo"
      RUBY
    end

    it "refuses to leave invalid Ruby behind", :aggregate_failures do
      brewfile.write(%Q(brew "foo"\n))
      brewfile.rewind
      allow(Prism).to receive(:parse_success?).and_return(false)

      expect { remover.remove("foo", type: :none, global: false, file: brewfile.path) }
        .to raise_error(RuntimeError, /\ARemoving these entries would leave invalid Ruby syntax in .+\.\z/)
      expect(File.read(brewfile.path)).to eq(%Q(brew "foo"\n))
    end

    it "suggests `--formula` when only a formula alias could match", :aggregate_failures do
      allow(Formulary).to receive(:factory).with("foo-alias").and_return(formula("foo", url: "foo-1.0"))
      brewfile.write(%Q(brew "foo"\n))
      brewfile.rewind

      expect { remover.remove("foo-alias", type: :none, global: false, file: brewfile.path) }
        .to output(/No matching entries found in Brewfile\. Try again with `--formula`/).to_stderr
      expect(File.read(brewfile.path)).to eq(%Q(brew "foo"\n))
    end
  end
end
