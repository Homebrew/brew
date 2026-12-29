# typed: true
# frozen_string_literal: true

require "descriptions"

RSpec.describe Descriptions do
  subject(:descriptions) { described_class.new(descriptions_hash) }

  let(:descriptions_hash) { {} }

  it "can print description for a core Formula" do
    descriptions_hash["homebrew/core/foo"] = "Core foo"
    expect { descriptions.print }.to output("foo: Core foo\n").to_stdout
  end

  it "can print description for an external Formula" do
    descriptions_hash["somedev/external/foo"] = "External foo"
    expect { descriptions.print }.to output("somedev/external/foo: External foo\n").to_stdout
  end

  it "can print descriptions for duplicate Formulae" do
    descriptions_hash["homebrew/core/foo"] = "Core foo"
    descriptions_hash["somedev/external/foo"] = "External foo"

    expect { descriptions.print }.to output(
      <<~EOS,
        foo: Core foo
        somedev/external/foo: External foo
      EOS
    ).to_stdout
  end

  context "for duplicate core and external Formulae" do
    before do
      descriptions_hash["homebrew/core/foo"] = "Core foo"
      descriptions_hash["somedev/external/foo"] = "External foo"
      descriptions_hash["otherdev/external/foo"] = "Other external foo"
    end

    it "can print descriptions" do
      expect { descriptions.print }.to output(
        <<~EOS,
          foo: Core foo
          otherdev/external/foo: Other external foo
          somedev/external/foo: External foo
        EOS
      ).to_stdout
    end
  end

  it "can print description for a cask" do
    descriptions_hash["homebrew/cask/foo"] = ["Foo", "Cask foo"]
    expect { descriptions.print }.to output("foo: (Foo) Cask foo\n").to_stdout
  end

  it "skips formulae without a description" do
    descriptions_hash["homebrew/core/foo"] = nil

    expect { descriptions.print }.not_to output.to_stdout
  end

  it "skips casks without a description" do
    descriptions_hash["homebrew/cask/foo"] = ["Foo", nil]

    expect { descriptions.print }.not_to output.to_stdout
  end

  it "prints casks without a description when requested" do
    descriptions_hash["homebrew/cask/foo"] = ["Foo", nil]

    expect { descriptions.print(show_missing: true) }.to output("foo: (Foo) [no description]\n").to_stdout
  end

  it "prints casks with an incomplete description" do
    descriptions_hash["homebrew/cask/foo"] = ["Foo"]

    expect { descriptions.print(show_missing: true) }.to output("foo: (Foo) [no description]\n").to_stdout
  end

  context "for interactive formula descriptions" do
    before do
      allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)
      descriptions_hash["homebrew/core/foo"] = "Core foo"

      allow(Formula).to receive(:installed).and_return([instance_double(Formula, full_name: "foo")])
      formula = instance_double(Formula, any_version_installed?: true, deprecated?: false, disabled?: false,
                                         incompatible?: false)
      allow(Formulary).to receive(:factory).with("homebrew/core/foo").and_return(formula)
    end

    it "prints trailing status" do
      expect { descriptions.print }.to output(/foo .*: Core foo/).to_stdout
    end
  end

  context "when two formulae share a name" do
    before do
      allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)
      ENV["HOMEBREW_NO_EMOJI"] = "1"
      descriptions_hash["foo"] = "Core foo"
      descriptions_hash["somedev/external/foo"] = "External foo"
      fork = instance_double(Formula, name: "foo", full_name: "somedev/external/foo",
                                      disabled?: false, deprecated?: false, incompatible?: false)
      allow(Formula).to receive(:installed).and_return([fork])
      allow(Formulary).to receive(:factory).and_return(fork)
    end

    it "marks only the installed tap" do
      expect do
        descriptions.print
      end.to output("foo: Core foo\nsomedev/external/foo (installed): External foo\n").to_stdout
    end
  end

  it "marks incompatible formulae in interactive descriptions, even deprecated ones" do
    allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)
    descriptions_hash["homebrew/core/foo"] = "Core foo"

    formula = instance_double(Formula, deprecated?: true, disabled?: false, incompatible?: true)
    allow(Formulary).to receive(:factory).with("homebrew/core/foo").and_return(formula)

    expect { descriptions.print }.to output(/foo .*\(incompatible\).*: Core foo/).to_stdout
  end

  context "for their status" do
    before do
      allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)
      descriptions_hash["homebrew/cask/foo"] = ["Foo", "Cask foo"]

      formula = instance_double(Formula, deprecated?: true, disabled?: false, incompatible?: false)
      cask = instance_double(Cask::Cask, deprecated?: false, disabled?: false, incompatible?: true)
      allow(Formulary).to receive(:factory).with("homebrew/cask/foo").and_return(formula)
      allow(Cask::CaskLoader).to receive(:load).with("homebrew/cask/foo").and_return(cask)
    end

    it "loads cask entries as casks" do
      expect { descriptions.print }.to output(/foo .*\(incompatible\).*: \(Foo\) Cask foo/).to_stdout
    end
  end

  test_each([[false, "deprecated"], [true, "disabled"]]) do |disabled, status|
    context "with #{status} in metadata" do
      let(:test_descriptions) do
        described_class.new(
          descriptions_hash,
          status_data: { "homebrew/core/foo" => { deprecated: true, disabled: } },
        )
      end

      before do
        allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)
        descriptions_hash["homebrew/core/foo"] = "Core foo"

        test_descriptions

        allow(Formula).to receive(:installed).and_return(
          [instance_double(Formula, full_name: "foo")],
        )
      end

      it "shows the status without loading the formula" do
        aggregate_failures do
          expect(Formulary).not_to receive(:factory)
          expect(Cask::CaskLoader).not_to receive(:load)

          expect { test_descriptions.print }.to output(/foo .*#{status}.*: Core foo/).to_stdout
        end
      end
    end
  end

  context "without loading formulae" do
    let(:test_descriptions) do
      described_class.new(
        descriptions_hash,
        status_data: { "homebrew/core/foo" => { deprecated: true, disabled: false, incompatible: true } },
      )
    end

    before do
      allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)
      descriptions_hash["homebrew/core/foo"] = "Core foo"

      test_descriptions
    end

    it "prefers cached incompatible metadata over deprecated", :aggregate_failures do
      expect(Formulary).not_to receive(:factory)

      expect { test_descriptions.print }.to output(/foo .*\(incompatible\).*: Core foo/).to_stdout
    end
  end

  it "prints interactive descriptions of formulae that are no longer available" do
    allow_any_instance_of(StringIO).to receive(:tty?).and_return(true)
    descriptions_hash["somedev/external/foo"] = "External foo"
    allow(Formula).to receive(:installed).and_return([])
    allow(Formulary).to receive(:factory).and_raise(FormulaUnavailableError.new("somedev/external/foo"))

    expect { descriptions.print }.to output("somedev/external/foo: External foo\n").to_stdout
  end

  describe ".search" do
    let(:cache_store) { { "bar" => "Something else", "baz" => "Unrelated", "foo" => "Needs bar" } }

    it "searches names only" do
      expect { described_class.search("bar", Descriptions::SearchField::Name, cache_store).print }
        .to output("bar: Something else\n").to_stdout
    end

    it "searches both names and descriptions" do
      expect { described_class.search("bar", Descriptions::SearchField::Either, cache_store).print }
        .to output("bar: Something else\nfoo: Needs bar\n").to_stdout
    end
  end
end
