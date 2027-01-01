# typed: true
# frozen_string_literal: true

require_relative "../../cli/parser"

RSpec.describe Homebrew::CLI::Parser do
  before { stub_const("Cmd", Class.new(Homebrew::AbstractCommand)) }

  describe "cask checksum policy" do
    subject(:parser) do
      described_class.new(Cmd) do
        switch "--force"
        switch "--require-sha", env: :cask_opts_require_sha
      end
    end

    it "does not require checksums by default" do
      ENV.delete("HOMEBREW_CASK_OPTS")
      ENV.delete("HOMEBREW_CASK_OPTS_REQUIRE_SHA")

      expect(parser.parse([]).cask_require_sha?).to be false
    end

    it "honours an environment checksum requirement" do
      ENV["HOMEBREW_CASK_OPTS"] = "--require-sha"

      expect(parser.parse([]).cask_require_sha?).to be true
    end

    it "allows force to override an environment-only requirement" do
      ENV["HOMEBREW_CASK_OPTS"] = "--require-sha"

      expect(parser.parse(["--force"]).cask_require_sha?).to be false
    end

    it "preserves an explicit requirement with force" do
      expect(parser.parse(["--require-sha", "--force"]).cask_require_sha?).to be true
    end

    it "preserves an explicit requirement when the environment also requires it" do
      ENV["HOMEBREW_CASK_OPTS"] = "--require-sha"

      expect(parser.parse(["--force", "--require-sha"]).cask_require_sha?).to be true
    end
  end

  describe "test switch options" do
    subject(:parser) do
      described_class.new(Cmd) do
        switch "--more-verbose", description: "Flag for higher verbosity"
        switch "--pry", env: :pry
        switch "--foo", env: :foo
        switch "--bar", env: :bar
        switch "--hidden", hidden: true
      end
    end

    before do
      allow(Homebrew::EnvConfig).to receive(:pry?).and_return(true)
      allow(ENV).to receive(:fetch).and_call_original
      allow(ENV).to receive(:fetch).with("HOMEBREW_FOO", nil).and_return("")
      allow(ENV).to receive(:fetch).with("HOMEBREW_BAR", nil).and_return("1")
    end

    context "when using binary options" do
      subject(:parser) do
        described_class.new(Cmd) do
          switch "--[no-]positive"
        end
      end

      it "does not create no_positive?" do
        args = parser.parse(["--no-positive"])
        expect { args.no_positive? }.to raise_error(NoMethodError)
      end

      it "sets the positive name to false if the negative switch is passed" do
        args = parser.parse(["--no-positive"])
        expect(args).not_to be_positive
      end

      it "sets the positive name to true if the positive switch is passed" do
        args = parser.parse(["--positive"])
        expect(args).to be_positive
      end

      it "does not set the positive name if the positive switch is not passed" do
        args = parser.parse([])
        expect(args.positive?).to be_nil
      end
    end

    context "when using negative options" do
      subject(:parser) do
        described_class.new(Cmd) do
          switch "--no-positive"
        end
      end

      it "does not set the positive name" do
        args = parser.parse(["--no-positive"])
        expect { args.positive? }.to raise_error(NoMethodError)
      end

      it "fails when using the positive name" do
        expect do
          parser.parse(["--positive"])
        end.to raise_error(/invalid option/)
      end

      it "sets the negative name to true if the negative switch is passed" do
        args = parser.parse(["--no-positive"])
        expect(args.no_positive?).to be true
      end
    end

    context "when `ignore_invalid_options` is true" do
      it "passes through invalid options" do
        args = parser.parse(["-v", "named-arg", "--not-a-valid-option"], ignore_invalid_options: true)
        expect(args).to have_attributes(remaining: eq(["named-arg", "--not-a-valid-option"]), named: be_empty)
      end
    end

    it "flattens arguments after `--` into remaining" do
      args = parser.parse(["-v", "--", "foo", "bar"])
      expect(args.remaining).to eq ["--", "foo", "bar"]
    end

    it "parses short option" do
      args = parser.parse(["-v"])
      expect(args).to be_verbose
    end

    it "parses a single valid option" do
      args = parser.parse(["--verbose"])
      expect(args).to be_verbose
    end

    it "parses a valid option along with few unnamed args" do
      args = parser.parse(%w[--verbose unnamed args])
      expect(args).to be_verbose.and have_attributes(named: %w[unnamed args])
    end

    it "parses a single option and checks other options to be false" do
      args = parser.parse(["--verbose"])
      expect(args).to be_verbose.and have_attributes(more_verbose?: be(false))
    end

    it "sets the correct value for a hidden switch" do
      args = parser.parse([])
      expect(args.hidden?).to be false
    end

    it "raises an exception and outputs help text when an invalid option is passed" do
      expect { parser.parse(["--random"]) }.to raise_error(OptionParser::InvalidOption, /--random/)
                                           .and output(/Usage: brew/).to_stderr
    end

    it "maps environment var to an option" do
      args = parser.parse([])
      expect(args).to have_attributes(pry?: be(true), foo?: be(false), bar?: be(true))
    end
  end

  describe "ask environment variable precedence" do
    subject(:parser) do
      described_class.new(Cmd) do
        switch "--no-ask", "--yes", "-y", env: :no_ask
        switch "--ask",    env: :ask
        conflicts "--ask", "--no-ask"
      end
    end

    it "lets HOMEBREW_NO_ASK override default ask mode" do
      with_env(HOMEBREW_NO_ASK: "1") do
        expect(parser.parse([]).no_ask?).to be(true)
      end
    end

    it "lets --ask override HOMEBREW_NO_ASK" do
      with_env(HOMEBREW_NO_ASK: "1") do
        args = parser.parse(["--ask"])
        expect(args).to have_attributes(ask?: be(true), no_ask?: be(false))
      end
    end

    it "lets --no-ask, --yes and -y override default ask mode", :aggregate_failures do
      expect(parser.parse(["--no-ask"]).no_ask?).to be(true)
      expect(described_class.new(Cmd) do
        switch "--no-ask", "--yes", "-y", env: :no_ask
      end.parse(["--yes"])).to have_attributes(no_ask?: true)
      expect(described_class.new(Cmd) do
        switch "--no-ask", "--yes", "-y", env: :no_ask
      end.parse(["-y"])).to have_attributes(no_ask?: true)
    end
  end

  describe "describe environment variable precedence" do
    subject(:parser) do
      described_class.new(Cmd) do
        switch "--no-describe", env: :bundle_no_describe
        switch "--describe",    env: :bundle_describe
        conflicts "--describe", "--no-describe"
      end
    end

    it "lets --describe override HOMEBREW_BUNDLE_NO_DESCRIBE" do
      with_env(HOMEBREW_BUNDLE_NO_DESCRIBE: "1") do
        args = parser.parse(["--describe"])
        expect(args).to have_attributes(describe?: be(true), no_describe?: be(false))
      end
    end
  end

  describe "test long flag options" do
    subject(:parser) do
      described_class.new(Cmd) do
        flag        "--filename=", description: "Name of the file"
        comma_array "--files",     description: "Comma-separated filenames"
        flag        "--hidden=",      hidden: true
        comma_array "--hidden-array", hidden: true
      end
    end

    it "parses a long flag option with its argument" do
      args = parser.parse(["--filename=random.txt"])
      expect(args.filename).to eq "random.txt"
    end

    it "raises an exception when a flag's required value is not passed" do
      expect { parser.parse(["--filename"]) }.to raise_error(OptionParser::MissingArgument, /--filename/)
    end

    it "parses a comma array flag option" do
      args = parser.parse(["--files=random1.txt,random2.txt"])
      expect(args.files).to eq %w[random1.txt random2.txt]
    end

    it "sets the correct value for hidden flags" do
      args = parser.parse(["--hidden=foo", "--hidden-array=bar,baz"])
      expect(args).to have_attributes(hidden: "foo", hidden_array: %w[bar baz])
    end
  end

  describe "test short flag options" do
    subject(:parser) do
      described_class.new(Cmd) do
        flag "-f", "--filename=", description: "Name of the file"
      end
    end

    it "parses a short flag option with its argument" do
      args = parser.parse(["--filename=random.txt"])
      expect([args.filename, args.f]).to all(eq("random.txt"))
    end
  end

  describe "test constraints for flag options" do
    subject(:parser) do
      described_class.new(Cmd) do
        flag "--flag1="
        flag "--flag2=", depends_on: "--flag1="
        flag "--flag3="

        conflicts "--flag1", "--flag3"
      end
    end

    it "raises exception on depends_on constraint violation" do
      expect { parser.parse(["--flag2=flag2"]) }.to raise_error(Homebrew::CLI::OptionConstraintError)
    end

    it "raises exception for conflict violation" do
      expect { parser.parse(["--flag1=flag1", "--flag3=flag3"]) }.to raise_error(Homebrew::CLI::OptionConflictError)
    end

    it "raises no exception" do
      args = parser.parse(["--flag1=flag1", "--flag2=flag2"])
      expect(args).to have_attributes(flag1: "flag1", flag2: "flag2")
    end

    it "raises no exception for optional dependency" do
      args = parser.parse(["--flag3=flag3"])
      expect(args.flag3).to eq "flag3"
    end
  end

  describe "test invalid constraints" do
    subject(:parser) do
      described_class.new(Cmd) do
        flag "--flag1="
        flag "--flag2=", depends_on: "--flag1="

        conflicts "--flag1", "--flag2"
      end
    end

    it "raises exception due to invalid constraints" do
      expect { parser.parse([]) }.to raise_error(Homebrew::CLI::InvalidConstraintError)
    end
  end

  describe "test constraints for switch options" do
    subject(:parser) do
      described_class.new(Cmd) do
        switch "-a", "--switch-a", env: "switch_a"
        switch "-b", "--switch-b", env: "switch_b"
        switch "--switch-c", depends_on: "--switch-a"

        conflicts "--switch-a", "--switch-b"
      end
    end

    it "raises exception on depends_on constraint violation" do
      expect { parser.parse(["--switch-c"]) }.to raise_error(Homebrew::CLI::OptionConstraintError)
    end

    it "raises exception for conflict violation" do
      expect { parser.parse(["-ab"]) }.to raise_error(Homebrew::CLI::OptionConflictError)
    end

    it "raises no exception" do
      args = parser.parse(["--switch-a", "--switch-c"])
      expect([args.switch_a?, args.switch_c?]).to all(be(true))
    end

    it "raises no exception for optional dependency" do
      args = parser.parse(["--switch-b"])
      expect(args.switch_b?).to be true
    end

    it "prioritizes cli arguments over env vars when they conflict" do
      without_partial_double_verification do
        allow(Homebrew::EnvConfig).to receive_messages(switch_a?: true, switch_b?: false)
      end
      args = parser.parse(["--switch-b"])
      expect([args.switch_a?, args]).to match([be(false), be_switch_b])
    end

    it "raises an exception on constraint violation when both are env vars" do
      without_partial_double_verification do
        allow(Homebrew::EnvConfig).to receive_messages(switch_a?: true, switch_b?: true)
      end
      expect { parser.parse([]) }.to raise_error(Homebrew::CLI::OptionConflictError)
    end

    it "names short switches in a conflict violation" do
      parser = described_class.new(Cmd) do
        switch "-a"
        switch "-b"
        conflicts "-a", "-b"
      end

      expect { parser.parse(%w[-a -b]) }
        .to raise_error(Homebrew::CLI::OptionConflictError,
                        "Invalid usage: Options -a and -b are mutually exclusive.")
    end
  end

  describe "test immutability of args" do
    subject(:parser) do
      described_class.new(Cmd) do
        switch "-a", "--switch-a"
        switch "-b", "--switch-b"
      end
    end

    it "raises exception when arguments were already parsed" do
      parser.parse(["--switch-a"])
      expect { parser.parse(["--switch-b"]) }.to raise_error(RuntimeError, /Arguments were already parsed!/)
    end
  end

  describe "test inferrability of args" do
    subject(:parser) do
      described_class.new(Cmd) do
        switch "--switch-a"
        switch "--switch-b"
        switch "--foo-switch"
        flag "--flag-foo="
        comma_array "--comma-array-foo"
      end
    end

    it "parses a valid switch that uses `_` instead of `-`" do
      args = parser.parse(["--switch_a"])
      expect(args).to be_switch_a
    end

    it "parses a valid flag that uses `_` instead of `-`" do
      args = parser.parse(["--flag_foo=foo.txt"])
      expect(args.flag_foo).to eq "foo.txt"
    end

    it "parses a valid comma_array that uses `_` instead of `-`" do
      args = parser.parse(["--comma_array_foo=foo.txt,bar.txt"])
      expect(args.comma_array_foo).to eq %w[foo.txt bar.txt]
    end

    it "raises an error when option is ambiguous" do
      expect { parser.parse(["--switch"]) }.to raise_error(RuntimeError, /ambiguous option: --switch/)
    end

    it "inferrs the option from an abbreviated name" do
      args = parser.parse(["--foo"])
      expect(args).to be_foo_switch
    end
  end

  describe "test argv extensions" do
    subject(:parser) do
      described_class.new(Cmd) do
        switch "--foo"
        flag   "--bar"
        switch "-s"
      end
    end

    it "#options_only" do
      args = parser.parse(["--foo", "--bar=value", "-v", "-s", "a", "b", "cdefg"])
      expect(args.options_only).to eq %w[--verbose --foo --bar=value -s]
    end

    it "#flags_only" do
      args = parser.parse(["--foo", "--bar=value", "-v", "-s", "a", "b", "cdefg"])
      expect(args.flags_only).to eq %w[--verbose --foo --bar=value]
    end

    it "#value returns the value passed to a flag", :aggregate_failures do
      args = parser.parse(["--foo", "--bar=value"])

      expect(args.value("bar")).to eq "value"
      expect(args.value("foo")).to be_nil
    end

    it "#include_test_formulae returns the named formulae when `--include-test` is passed" do
      parser.switch "--include-test"
      stub_formula_loader formula("foo", url: "https://brew.sh/foo-1.0.tar.gz")

      expect(parser.parse(["--include-test", "foo"]).include_test_formulae).to eq ["foo"]
    end

    it "#named returns an array of non-option arguments" do
      args = parser.parse(["foo", "-v", "-s"])
      expect(args.named).to eq ["foo"]
    end

    it "#named returns an empty array when there are no named arguments" do
      args = parser.parse([])
      expect(args.named).to be_empty
    end
  end

  describe "formula options" do
    subject(:parser) do
      described_class.new(Cmd) do
        formula_options
      end
    end

    let(:api_cache) { mktmpdir }

    before do
      stub_const("Homebrew::API::HOMEBREW_CACHE_API", api_cache)
      allow(Homebrew::EnvConfig).to receive(:no_install_from_api?).and_return(false)
    end

    it "registers options from the supplied formula" do
      supplied = formula "foo", url: "https://brew.sh/foo-1.0.tar.gz" do
        T.bind(self, T.class_of(Formula))
        option "with-extra"
      end

      expect(parser.parse(["--with-extra"], formula: supplied).flags_only).to include("--with-extra")
    end

    it "does not inflate API-backed formulae" do
      (api_cache/"formula_names.txt").write("foo\n")

      expect(Formulary).not_to receive(:factory)
      parser.parse(["foo"])
    end

    it "skips formula options when an abbreviated switch selects casks" do
      parser.switch "--cask", "--casks"
      expect(Formulary).not_to receive(:factory)

      parser.parse(["--cas", "thirdparty/foo/bar"])
    end

    it "reads API cache files once for multiple formulae", :aggregate_failures do
      (api_cache/"formula_names.txt").write("foo\n")
      (api_cache/"formula_aliases.txt").write("bar|foo\n")
      reads = Hash.new(0)
      allow_any_instance_of(Pathname).to receive(:read).and_wrap_original do |method|
        reads[method.receiver.basename.to_s] += 1
        method.call
      end

      expect(Formulary).not_to receive(:factory)
      parser.parse(%w[foo bar])
      expect(reads).to eq("formula_names.txt" => 1, "formula_aliases.txt" => 1)
    end

    it "inflates API-backed formulae when commands access them", :aggregate_failures do
      (api_cache/"formula_names.txt").write("foo\n")
      full_formula = formula "foo", path: api_cache/"foo.rb", tap: Tap.fetch("user/repo") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/foo-1.0.tar.gz"
        version "1.0"
      end

      expect(Formulary).to receive(:factory).once.and_return(full_formula)
      expect(parser.parse(["foo"]).named.to_formulae).to eq([full_formula])
    end

    it "does not inflate API-backed formula aliases or renames" do
      (api_cache/"formula_aliases.txt").write("foo-alias|foo\nfoo-old|foo\n")

      expect(Formulary).not_to receive(:factory)
      parser.parse(%w[foo-alias foo-old])
    end

    it "uses API metadata already loaded when the cache files are missing" do
      allow(Homebrew::API::Internal).to receive(:formula_hashes_cached?).and_return(true)
      allow(Homebrew::API).to receive_messages(formula_name?: false, formula_aliases: { "foo-alias" => "foo" },
                                               formula_renames: { "foo-old" => "foo" })
      allow(Homebrew::API).to receive(:formula_name?).with("foo").and_return(true)

      expect(Formulary).not_to receive(:factory)
      parser.parse(%w[foo foo-alias foo-old])
    end

    it "does not inflate a fully qualified core formula without API caches" do
      allow(Homebrew::API::Internal).to receive(:formula_hashes_cached?).and_return(false)

      expect(Formulary).not_to receive(:factory)
      parser.parse(["homebrew/core/foo"])
    end

    it "inflates other formulae to parse their options" do
      allow(Homebrew::API::Internal).to receive(:formula_hashes_cached?).and_return(false)
      options = Options.create(["--with-foo"])
      formula = instance_double(Formula, name: "foo", options:)

      expect(Formulary).to receive(:factory).and_return(formula)
      parser.parse(%w[foo --with-foo])
    end

    it "accepts a formula option that takes a value" do
      allow(Homebrew::API::Internal).to receive(:formula_hashes_cached?).and_return(false)
      options = Options.create(["--with-foo="])
      allow(Formulary).to receive(:factory).and_return(instance_double(Formula, name: "foo", options:))

      expect(parser.parse(%w[foo --with-foo=bar])).to have_attributes(with_foo: "bar")
    end

    it "inflates the head spec of formulae when `--HEAD` is not a declared option" do
      allow(Homebrew::API::Internal).to receive(:formula_hashes_cached?).and_return(false)
      formula = instance_double(Formula, name: "foo", options: Options.new)

      expect(Formulary).to receive(:factory).with("foo", :head, flags: ["--HEAD"]).and_return(formula)
      parser.parse(%w[--HEAD foo], ignore_invalid_options: true)
    end

    it "inflates formulae when API installs are disabled" do
      allow(Homebrew::EnvConfig).to receive(:no_install_from_api?).and_return(true)
      formula = instance_double(Formula, name: "foo", options: Options.new)

      expect(Formulary).to receive(:factory).and_return(formula)
      parser.parse(["foo"])
    end
  end

  describe "usage banner generation" do
    it "includes `[options]` if more than two non-global options are available" do
      parser = described_class.new(Cmd) do
        switch "--foo"
        switch "--baz"
        switch "--bar"
      end
      expect(parser.generate_help_text).to include("[options]")
    end

    it "includes individual options if less than two non-global options are available" do
      parser = described_class.new(Cmd) do
        switch "--foo"
        switch "--bar"
      end
      expect(parser.generate_help_text).to include("[--foo] [--bar]")
    end

    it "formats flags correctly when less than two non-global options are available" do
      parser = described_class.new(Cmd) do
        flag "--foo"
        flag "--bar="
      end
      expect(parser.generate_help_text).to include("[--foo] [--bar=]")
    end

    it "formats comma arrays correctly when less than two non-global options are available" do
      parser = described_class.new(Cmd) do
        comma_array "--foo"
      end
      expect(parser.generate_help_text).to include("[--foo=]")
    end

    it "does not include hidden options" do
      parser = described_class.new(Cmd) do
        switch "--foo", hidden: true
      end
      expect(parser.generate_help_text).not_to include("[--foo]")
    end

    it "doesn't include `[options]` if non non-global options are available" do
      parser = described_class.new(Cmd)
      expect(parser.generate_help_text).not_to include("[options]")
    end

    it "includes a description" do
      parser = described_class.new(Cmd) do
        description <<~EOS
          This command does something
        EOS
      end
      expect(parser.generate_help_text).to include("This command does something")
    end

    it "allows the usage banner to be overridden" do
      parser = described_class.new(Cmd) do
        usage_banner "`test` [foo] <bar>"
      end
      expect(parser.generate_help_text).to include("test [foo] bar")
    end

    it "allows a usage banner and a description to be overridden" do
      parser = described_class.new(Cmd) do
        usage_banner "`test` [foo] <bar>"
        description <<~EOS
          This command does something
        EOS
      end
      expect(parser.generate_help_text).to include("test [foo] bar", "This command does something")
    end

    it "underlines URLs when colour is enabled" do
      ENV["HOMEBREW_COLOR"] = "1"
      parser = described_class.new(Cmd) do
        description "See <https://brew.sh> for more."
      end

      expect(parser.generate_help_text).to match(%r{See (\e\[4m)+https://brew\.sh(\e\[\d+m)+ for more\.})
    end

    it "documents an environment variable that also needs another option to enable a switch" do
      parser = described_class.new(Cmd) do
        switch "--global"
        switch "--cleanup", description: "Clean up.", env: [:foo, "--global"]
      end

      expect(parser.processed_options).to include(
        [nil, "--cleanup", "Clean up. Enabled by default if `$HOMEBREW_FOO` is set and `--global` is passed.", false],
      )
    end

    it "shows the correct usage for no named argument" do
      parser = described_class.new(Cmd) do
        named_args :none
      end
      expect(parser.generate_help_text).to match(/^Usage: [^\[]+$/s)
    end

    it "shows the correct usage for a single typed argument" do
      parser = described_class.new(Cmd) do
        named_args :formula, number: 1
      end
      expect(parser.generate_help_text).to match(/^Usage: .* formula$/s)
    end

    it "shows the correct usage for a subcommand argument with a maximum" do
      parser = described_class.new(Cmd) do
        named_args %w[off on], max: 1
      end
      expect(parser.generate_help_text).to match(/^Usage: .* \[subcommand\]$/s)
    end

    it "shows the correct usage for multiple typed argument with no maximum or minimum" do
      parser = described_class.new(Cmd) do
        named_args [:tap, :command]
      end
      expect(parser.generate_help_text).to match(/^Usage: .* \[tap|command ...\]$/s)
    end

    it "shows the correct usage for a subcommand argument with a minimum of 1" do
      parser = described_class.new(Cmd) do
        named_args :installed_formula, min: 1
      end
      expect(parser.generate_help_text).to match(/^Usage: .* installed_formula \[...\]$/s)
    end

    it "shows the correct usage for a subcommand argument with a minimum greater than 1" do
      parser = described_class.new(Cmd) do
        named_args :installed_formula, min: 2
      end
      expect(parser.generate_help_text).to match(/^Usage: .* installed_formula ...$/s)
    end
  end

  describe "named_args" do
    let(:parser_none) do
      described_class.new(Cmd) do
        named_args :none
      end
    end
    let(:parser_number) do
      described_class.new(Cmd) do
        named_args number: 1
      end
    end

    it "doesn't allow :none passed with a number" do
      expect do
        described_class.new(Cmd) do
          named_args :none, number: 1
        end
      end.to raise_error(ArgumentError, /Do not specify both `number`, `min` or `max` with `named_args :none`/)
    end

    it "doesn't allow number and min" do
      expect do
        described_class.new(Cmd) do
          named_args number: 1, min: 1
        end
      end.to raise_error(ArgumentError, /Do not specify both `number` and `min` or `max`/)
    end

    it "doesn't accept fewer than the passed number of arguments" do
      expect { parser_number.parse([]) }.to raise_error(Homebrew::CLI::NumberOfNamedArgumentsError)
    end

    it "doesn't accept more than the passed number of arguments" do
      expect { parser_number.parse(["foo", "bar"]) }.to raise_error(Homebrew::CLI::NumberOfNamedArgumentsError)
    end

    it "accepts the passed number of arguments" do
      expect { parser_number.parse(["foo"]) }.not_to raise_error
    end

    it "doesn't accept any arguments with :none" do
      expect { parser_none.parse(["foo"]) }
        .to raise_error(Homebrew::CLI::MaxNamedArgumentsError, /This command does not take named arguments/)
    end

    it "accepts no arguments with :none" do
      expect { parser_none.parse([]) }.not_to raise_error
    end

    it "displays the correct error message with no arg types and min" do
      parser = described_class.new(Cmd) do
        named_args min: 2
      end
      expect { parser.parse([]) }.to raise_error(
        Homebrew::CLI::MinNamedArgumentsError, /This command requires at least 2 named arguments/
      )
    end

    it "displays the correct error message with no arg types and number" do
      parser = described_class.new(Cmd) do
        named_args number: 2
      end
      expect { parser.parse([]) }.to raise_error(
        Homebrew::CLI::NumberOfNamedArgumentsError, /This command requires exactly 2 named arguments/
      )
    end

    it "displays the correct error message with no arg types and max" do
      parser = described_class.new(Cmd) do
        named_args max: 1
      end
      expect { parser.parse(%w[foo bar]) }.to raise_error(
        Homebrew::CLI::MaxNamedArgumentsError, /This command does not take more than 1 named argument/
      )
    end

    it "displays the correct error message with an array of strings" do
      parser = described_class.new(Cmd) do
        named_args %w[on off], number: 1
      end
      expect { parser.parse([]) }.to raise_error(
        Homebrew::CLI::NumberOfNamedArgumentsError, /This command requires exactly 1 subcommand/
      )
    end

    it "displays the correct error message with an array of symbols" do
      parser = described_class.new(Cmd) do
        named_args [:formula, :cask], min: 1
      end
      expect { parser.parse([]) }.to raise_error(
        Homebrew::CLI::MinNamedArgumentsError, /This command requires at least 1 formula or cask argument/
      )
    end

    it "displays the correct error message with an array of symbols and max" do
      parser = described_class.new(Cmd) do
        named_args [:formula, :cask], max: 1
      end
      expect { parser.parse(%w[foo bar]) }.to raise_error(
        Homebrew::CLI::MaxNamedArgumentsError, /This command does not take more than 1 formula or cask argument/
      )
    end

    it "accepts commands with :command" do
      parser = described_class.new(Cmd) do
        named_args :command
      end
      expect { parser.parse(["--prefix", "--version"]) }.not_to raise_error
    end

    it "doesn't accept invalid options with :command" do
      parser = described_class.new(Cmd) do
        named_args :command
      end
      expect { parser.parse(["--not-a-command"]) }.to raise_error(OptionParser::InvalidOption, /--not-a-command/)
    end
  end

  describe "subcommands" do
    def subcommand_parser
      Homebrew::CLI::Parser.new(Cmd) do
        usage_banner "`test` [<subcommand>]"
        description "Test command."
        switch "--global"

        subcommand "install", default: true do
          usage_banner <<~EOS
            `brew test install`:
            Install dependencies.
          EOS
          switch "--force"
          named_args :none
        end

        subcommand "info", aliases: ["i"] do
          usage_banner <<~EOS
            `brew test info` <service>:
            Show service information.
          EOS
          switch "--json"
          named_args :service, min: 1
        end
      end
    end

    context "with subcommands" do
      let(:parser) { subcommand_parser }

      it "exposes their metadata as named arguments", :aggregate_failures do
        expect(parser.named_args_type).to eq(%w[install info])
        expect(parser.subcommands.map(&:name)).to eq(%w[install info])
        expect(parser.subcommands.last.aliases).to eq(["i"])
        expect(parser.subcommands.last.description).to eq("Show service information.")
        expect(parser.subcommands.last.usage_banner).to include("`brew test info` <service>:")
      end
    end

    context "with a hidden subcommand" do
      let(:parser) do
        described_class.new(Cmd) do
          usage_banner "`test` [<subcommand>]"

          subcommand "install", default: true do
            usage_banner <<~EOS
              `brew test install`:
              Install dependencies.
            EOS
            named_args :none
          end

          subcommand "legacy" do
            usage_banner <<~EOS
              `brew test legacy`:
              Do nothing.
            EOS
            named_args :none
            hide_from_man_page!
          end
        end
      end

      it "hides only the subcommand when it is hidden from the man page", :aggregate_failures do
        expect(parser.hide_from_man_page).to be(false)
        expect(parser.subcommands.map { |subcommand| [subcommand.name, subcommand.hidden] })
          .to eq([["install", false], ["legacy", true]])
        expect(parser.generate_help_text).not_to include("legacy")
      end
    end

    it "combines subcommand usage banners with the main usage banner" do
      expect(subcommand_parser.usage_banner_text).to include("`brew test install`:", "Show service information.")
    end

    it "generates usage-error help for the matched subcommand", :aggregate_failures do
      help_text = subcommand_parser.generate_help_text(remaining_args: %w[info foo --force])
      expect(help_text).to include("Usage: brew test info service:", "Show service information.", "--json",
                                   "--global")
      expect(help_text).not_to include("--force", "Usage: brew test install")
    end

    it "generates usage-error help for the root command when no subcommand matches", :aggregate_failures do
      help_text = subcommand_parser.generate_help_text(remaining_args: ["unknown"])
      expect(help_text).to include("Usage: brew test [subcommand]", "Subcommands:", "install", "info", "--global")
      expect(help_text).not_to include("--force", "--json", "Usage: brew test install", "Usage: brew test info")
    end

    it "prints root command help for the help switch" do
      expect { subcommand_parser.parse(["--help"]) }
        .to output(/\A(?=.*Subcommands:)(?=.*--global)(?!.*--force)(?!.*--json)(?!.*Usage: brew test install)/m)
        .to_stdout
        .and raise_error(SystemExit)
    end

    it "prints matched subcommand help for the help switch" do
      expect { subcommand_parser.parse(%w[install --help]) }
        .to output(/\A(?=.*Usage: brew test install)(?=.*--force)(?=.*--global)(?!.*--json)(?!.*Subcommands:)/m)
        .to_stdout
        .and raise_error(SystemExit)
    end

    it "stores the canonical subcommand name" do
      args = subcommand_parser.parse(%w[i foo --json])

      expect(args).to have_attributes(subcommand: "info", named: eq(["foo"]), json?: be(true))
    end

    it "rejects multiple positional names when defining a subcommand" do
      expect do
        described_class.new(Cmd) do
          # Intentionally bypassing static arity checking to check runtime behaviour.
          T.unsafe(self).subcommand "install", "upgrade" # rubocop:disable Sorbet/ForbidTUnsafe
        end
      end.to raise_error(ArgumentError, /wrong number of arguments/)
    end

    it "uses the default subcommand when one is not passed" do
      args = subcommand_parser.parse(["--force"])

      expect(args).to have_attributes(subcommand: "install", force?: be(true))
    end

    it "validates named args for the matched subcommand" do
      expect { subcommand_parser.parse(["info"]) }
        .to raise_error(Homebrew::CLI::MinNamedArgumentsError, /at least 1 service argument/)
    end

    it "rejects options from other subcommands" do
      expect { subcommand_parser.parse(%w[info foo --force]) }
        .to raise_error(UsageError, /`info` subcommand does not accept the `--force` switch/)
    end

    it "lists a subcommand without a summary by its name only" do
      parser = described_class.new(Cmd) do
        usage_banner "`test` [<subcommand>]"
        subcommand "install" do
          named_args :none
        end
      end

      expect(parser.generate_help_text(remaining_args: [])).to include("Subcommands:\n  install\n\n")
    end

    it "requires the exact number of named arguments set for a subcommand", :aggregate_failures do
      parser = lambda do
        described_class.new(Cmd) do
          subcommand "info" do
            named_args :formula, number: 1
          end
        end
      end

      expect(parser.call.parse(%w[info foo]).named).to eq ["foo"]
      expect { parser.call.parse(%w[info foo bar]) }
        .to raise_error(Homebrew::CLI::NumberOfNamedArgumentsError, /requires exactly 1 formula argument/)
    end

    context "with an option limited to a subcommand by its alias" do
      let(:parser) do
        lambda do
          described_class.new(Cmd) do
            subcommand "install", aliases: ["i"] do
              named_args :none
            end

            subcommand "cleanup" do
              named_args :none
            end

            switch "--force", subcommands: "i"
          end
        end
      end

      it "accepts the option only for that subcommand", :aggregate_failures do
        expect(parser.call.subcommands_for_option("--force")).to eq(["install"])
        expect(parser.call.parse(%w[install --force])).to have_attributes(subcommand: "install", force?: true)
        expect { parser.call.parse(%w[cleanup --force]) }
          .to raise_error(UsageError, /`cleanup` subcommand does not accept the `--force` switch/)
      end
    end

    context "with a global option redeclared in a subcommand" do
      let(:parser) do
        lambda do
          described_class.new(Cmd) do
            subcommand "install", default: true do
              switch "-v", "--verbose", description: "Print output from commands as they are run."
              named_args :none
            end

            subcommand "cleanup" do
              named_args :none
            end
          end
        end
      end

      it "accepts the option on every subcommand", :aggregate_failures do
        expect(parser.call.parse(%w[install --verbose]).verbose?).to be(true)
        expect(parser.call.parse(%w[cleanup --verbose]).verbose?).to be(true)
        expect(parser.call.parse(%w[cleanup -v]).verbose?).to be(true)
      end
    end

    context "with subcommand option constraints" do
      let(:parser) do
        lambda do
          described_class.new(Cmd) do
            subcommand "install", default: true do
              switch "--cleanup"
              switch "--zap", depends_on: "--cleanup"
              named_args :none
            end

            subcommand "cleanup" do
              switch "--zap"
              named_args :none
            end
          end
        end
      end

      it "applies option constraints only for the matching subcommand", :aggregate_failures do
        expect { parser.call.parse(["--zap"]) }
          .to raise_error(Homebrew::CLI::OptionConstraintError, /`--zap` cannot be passed without `--cleanup`/)
        expect(parser.call.parse(%w[--cleanup --zap])).to have_attributes(subcommand: "install")
        expect(parser.call.parse(%w[cleanup --zap])).to have_attributes(subcommand: "cleanup")
      end
    end

    it "allows global options on all subcommands" do
      args = subcommand_parser.parse(%w[info foo --global])

      expect(args).to have_attributes(subcommand: "info", global?: be(true))
    end

    context "with subcommand aliases" do
      let(:parser) do
        described_class.new(Cmd) do
          subcommand "install", alias_options: { "upgrade" => "--upgrade" } do
            switch "--upgrade"
            switch "--force"
            named_args :none
          end
        end
      end

      it "applies the implied options", :aggregate_failures do
        args = parser.parse(%w[upgrade --force])

        expect(parser.subcommands.fetch(0).aliases).to eq(["upgrade"])
        expect(args).to have_attributes(subcommand: "install")
        expect(args).to have_attributes(upgrade?: true)
        expect(args).to have_attributes(force?: true)
      end
    end

    context "with a deprecated subcommand" do
      let(:parser) do
        described_class.new(Cmd) do
          subcommand "install", odeprecated: true do
            named_args :none
          end
        end
      end

      it "reports the deprecation" do
        expect { parser.parse(["install"]) }
          .to raise_error(MethodDeprecatedError, /the `install` subcommand.*deprecated/)
      end
    end

    context "with a disabled subcommand" do
      let(:parser) do
        described_class.new(Cmd) do
          subcommand "install", odisabled: true do
            named_args :none
          end
        end
      end

      it "disables the subcommand" do
        expect do
          parser.parse(["install"])
        end.to raise_error(MethodDeprecatedError, /the `install` subcommand.*disabled/)
      end
    end

    context "for root help" do
      let(:parser) do
        described_class.new(Cmd) do
          usage_banner "`test` [<subcommand>]"
          subcommand "install", odeprecated: true do
            named_args :none
          end
          subcommand "info" do
            named_args :none
          end
        end
      end

      it "hides deprecated subcommands" do
        expect(parser.generate_help_text).to include("info").and exclude("install")
      end
    end

    context "for a specific subcommand" do
      let(:parser) { subcommand_parser }

      let!(:install_options) { parser.processed_options_for_subcommand("install").map { |_, long| long } }

      it "returns options", :aggregate_failures do
        info_options = parser.processed_options_for_subcommand("info").map { |_, long| long }

        expect(install_options).to include("--force")
        expect(install_options).not_to include("--json")
        expect(info_options).to include("--json")
        expect(info_options).not_to include("--force")
      end
    end
  end

  describe "--cask" do
    context "without --formula switch" do
      subject(:parser) do
        described_class.new(Cmd) do
          switch "--cask"
        end
      end

      # Developers want to be able to use `audit` and `bump`
      # commands for formulae and casks on Linux.
      it "succeeds for developer commands" do
        require "dev-cmd/cat"
        args = Homebrew::DevCmd::Cat.new(["--cask", "cask_name"]).args
        expect(args.cask?).to be(true)
      end
    end

    context "with conflicting --formula switch" do
      subject(:parser) do
        described_class.new(Cmd) do
          switch "--cask"
          switch "--formula"
          conflicts "--cask", "--formula"
        end
      end

      it "throws an error when both defined" do
        expect { parser.parse(["--cask", "--formula"]) }
          .to raise_exception Homebrew::CLI::OptionConflictError
      end
    end
  end

  describe "--formula" do
    it "doesn't set --formula when not defined" do
      parser = described_class.new(Cmd)
      args = parser.parse([])
      expect(args.respond_to?(:formula?)).to be(false)
    end

    it "doesn't set --formula when defined" do
      parser = described_class.new(Cmd) do
        switch "--formula"
      end
      args = parser.parse([])
      expect(args).to have_attributes(formula?: false)
    end

    it "does not set --formula to true when --cask" do
      parser = described_class.new(Cmd) do
        switch "--cask"
      end
      args = parser.parse([])
      expect(args.respond_to?(:formula?)).to be(false)
    end
  end
end
