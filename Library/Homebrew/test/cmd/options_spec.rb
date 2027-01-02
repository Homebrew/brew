# typed: strict
# frozen_string_literal: true

require "cmd/options"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::OptionsCmd do
  it_behaves_like "parseable arguments"

  it "prints a given Formula's options", :integration_test do
    setup_test_formula "testball", <<~RUBY
      depends_on "bar" => :recommended
      livecheck { raise "unexpected livecheck" }
    RUBY

    expect { brew "options", "testball" }
      .to output("--with-foo\n\tBuild with foo\n--without-bar\n\tBuild without bar support\n\n").to_stdout
      .and not_to_output.to_stderr
      .and be_a_success
  end

  context "with `--installed`" do
    sig { params(formula_name: String, option_name: String).returns(Formula) }
    def formula_with_option(formula_name, option_name)
      formula(formula_name) do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/#{formula_name}-1.0"
        option "with-#{option_name}", "Build with #{option_name}"
      end
    end

    it "only prints the options of installed formulae" do
      installed = formula_with_option("installed", "foo")
      allow(Formula).to receive_messages(installed: [installed],
                                         all:       [installed, formula_with_option("uninstalled", "bar")])

      expect { described_class.new(["--installed"]).run }.to output("--with-foo\n\tBuild with foo\n\n").to_stdout
    end
  end

  context "with a formula that has options" do
    sig { returns(Formula) }
    let(:optioned) do
      formula("optioned") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/optioned-1.0"
        option "with-foo", "Build with foo"
        option "with-bar", "Build with bar"
      end
    end

    it "names each formula with options when no formula is given" do
      allow(Formula).to receive(:all).and_return([optioned, formula("plain", url: "https://brew.sh/plain-1.0")])

      expect { described_class.new([]).run }.to output(<<~EOS).to_stdout
        optioned
        --with-bar
        \tBuild with bar
        --with-foo
        \tBuild with foo

      EOS
    end

    it "prints the options of installed formulae with --installed and a formula" do
      allow(Formula).to receive(:installed).and_return([optioned])

      expect { described_class.new(["--installed", "plain"]).run }
        .to output("--with-bar\n\tBuild with bar\n--with-foo\n\tBuild with foo\n\n").to_stdout
    end

    it "prints the options on one line with --compact" do
      cmd = described_class.new(["--compact", "optioned"])
      allow(cmd.args.named).to receive(:to_formulae).and_return([optioned])

      expect { cmd.run }.to output("--with-bar --with-foo\n").to_stdout
    end
  end
end
