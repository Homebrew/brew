# typed: strict
# frozen_string_literal: true

require "help"

RSpec.describe Homebrew::Help do
  sig { params(name: String, contents: String).returns(Pathname) }
  def external_command_on_path(name, contents)
    path = mktmpdir/"brew-#{name}"
    path.write(contents)
    path.chmod(0755)
    ENV["PATH"] = "#{path.dirname}#{File::PATH_SEPARATOR}#{ENV.fetch("PATH")}"
    path
  end

  describe "::help" do
    it "prints the general help to standard error and fails when brew is run without arguments",
       :aggregate_failures do
      expect { described_class.help(empty_argv: true) }
        .to output("#{HOMEBREW_HELP_MESSAGE}\n").to_stderr
        .and raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
    end

    it "prints the general help before the usage error of an unknown command", :aggregate_failures do
      expect { described_class.help("idontexist1234", usage_error: "Unknown command!") }
        .to output("#{HOMEBREW_HELP_MESSAGE}\n\nError: Unknown command!\n").to_stderr
        .and raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
    end

    it "formats the comments of an external command as its help", :aggregate_failures do
      ENV["HOMEBREW_COLOR"] = "1"
      external_command_on_path("commented", <<~SH)
        #!/bin/bash
        #:  * `commented` <formula>:
        #:    Documented at <https://docs.brew.sh/Manpage>.
      SH

      usage = "\e[1mUsage: brew\e[0m \e[1mcommented\e[0m \e[4mformula\e[0m:\n"
      underlined_url = %r{Documented at (\e\[4m)+https://docs\.brew\.sh/Manpage(\e\[\d+m)+\.$}

      expect { described_class.help("commented") }
        .to output(a_string_starting_with(usage).and(matching(underlined_url))).to_stdout
        .and raise_error(SystemExit) { |error| expect(error.status).to eq(0) }
    end

    context "with an external command without help text" do
      sig { returns(Pathname) }
      let(:command_path) { external_command_on_path("undocumented", "#!/bin/bash\n") }

      it "prints the general help before a usage error", :aggregate_failures do
        ENV.delete("HOMEBREW_DEVELOPER")
        command_path

        expect { described_class.help("undocumented", usage_error: "Invalid usage!") }
          .to output("#{HOMEBREW_HELP_MESSAGE}\n\nError: Invalid usage!\n").to_stderr
          .and raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
      end

      it "warns developers that the command has no help text", :aggregate_failures do
        ENV["HOMEBREW_DEVELOPER"] = "1"

        expect { described_class.help("undocumented", usage_error: "Invalid usage!") }
          .to output(/\AWarning: No help text in: #{Regexp.escape(command_path.to_s)}\n/).to_stderr
          .and raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
      end
    end
  end
end
