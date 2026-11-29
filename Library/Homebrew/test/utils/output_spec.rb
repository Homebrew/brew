# typed: true
# frozen_string_literal: true

require "utils/output"
require "utils/github/actions"

RSpec.describe Utils::Output do
  def esc(code)
    /(?:\e\[\d+m)*\e\[#{code}m/
  end

  describe "#issue_reporting_message" do
    before do
      require "diagnostic"
      allow(Tty).to receive(:color?).and_return(false)
      allow(Homebrew::Diagnostic).to receive(:support_tiers).and_return([])
      allow(Homebrew::Diagnostic::Checks).to receive(:new)
        .and_return(instance_double(Homebrew::Diagnostic::Checks, supported_configuration_checks: []))
      allow(OS).to receive(:third_party_homebrew).and_return(nil)
      stub_const("OS::ISSUES_URL", "https://docs.brew.sh/Troubleshooting")
    end

    [2, 3].each do |tier|
      it "directs a Tier #{tier} failure in an official tap to Discussions" do
        T.bind(self, RSpec::Core::ExampleGroup)
        Homebrew::Diagnostic.support_tiers << tier
        expect(described_class.issue_reporting_message(CoreTap.instance)).to eq(<<~EOS.chomp)
          Please do not file Homebrew issues for problems specific to Tier #{tier}.
          Ask the community on Homebrew Discussions:
            https://github.com/orgs/Homebrew/discussions
        EOS
      end
    end

    it "suppresses every filing destination on an unsupported host, even with a provider" do
      allow(OS).to receive(:third_party_homebrew).and_return(OS::ThirdPartyHomebrew.new(issues_url: "https://example.com/support"))
      Homebrew::Diagnostic.support_tiers << :unsupported
      expect(described_class.issue_reporting_message(Tap.fetch("example", "tools")))
        .to eq("Do not file issues for this configuration.")
    end

    it "gives generic guidance for a provider without a support URL" do
      allow(OS).to receive(:third_party_homebrew).and_return(OS::ThirdPartyHomebrew.new)
      expect(described_class.issue_reporting_message(tier: 3))
        .to eq("Report problems specific to this configuration to the third-party provider.")
    end
  end

  describe "#opoo_once" do
    it "prints the same warning once across receivers" do
      expect do
        2.times { Class.new { include Utils::Output::Mixin }.new.opoo_once("foo") }
      end.to output("Warning: foo\n").to_stderr
    end

    it "prints distinct warnings" do
      expect do
        described_class.opoo_once("foo")
        described_class.opoo_once("bar")
      end.to output("Warning: foo\nWarning: bar\n").to_stderr
    end

    it "prints again after clearing the cache" do
      allow(described_class).to receive(:opoo)
      described_class.opoo_once("foo")
      described_class.clear_cache

      expect(described_class).to receive(:opoo).with("foo").once

      described_class.opoo_once("foo")
    end
  end

  describe ".claim_warning" do
    it "allows only one concurrent caller to claim a warning" do
      allow(described_class.cache).to receive(:[]).and_wrap_original do |original, message|
        original.call(message).tap { Thread.pass }
      end
      threads = Array.new(8) { Thread.new { described_class.claim_warning("foo") } }

      expect(threads.map(&:value).count(true)).to eq(1)
    end
  end

  describe ".section_break" do
    it "separates two sections with one blank line however often it is called" do
      expect do
        $stdout.puts "first"
        described_class.section_break
        described_class.section_break
        $stdout.puts "second"
      end.to output("first\n\nsecond\n").to_stdout
    end

    it "prints nothing before the first output" do
      expect do
        described_class.section_break
        $stdout.puts "first"
      end.to output("first\n").to_stdout
    end

    it "prints nothing after a blank line" do
      expect do
        $stdout.puts "first"
        $stdout.puts
        described_class.section_break
        $stdout.puts "second\n\n"
        described_class.section_break
        $stdout.puts "third"
      end.to output("first\n\nsecond\n\nthird\n").to_stdout
    end

    it "prints to the given stream" do
      expect do
        $stderr.puts "first"
        described_class.section_break($stderr)
        $stderr.puts "second"
      end.to output("first\n\nsecond\n").to_stderr
    end

    context "with two streams" do
      let(:files) { Array.new(2) { mktmpdir/"output" } }

      def with_stream(file)
        File.open(file, "a") do |stream|
          stream.sync = true
          stream.extend(Utils::Output::SectionTracking)
          yield stream
        end
      end

      it "takes the other stream's output into account when both write to the same place" do
        with_stream(files.fetch(0)) do |stdout|
          with_stream(files.fetch(0)) do |stderr|
            stdout.puts "first"
            described_class.section_break(stdout)
            described_class.section_break(stderr)
            stderr.puts "second"
            described_class.section_break(stdout)
            stdout.puts "third"
          end
        end

        expect(files.fetch(0).read).to eq("first\n\nsecond\n\nthird\n")
      end

      it "counts a newline after the other stream's unfinished line as ending that line" do
        with_stream(files.fetch(0)) do |stdout|
          with_stream(files.fetch(0)) do |stderr|
            stdout.puts "first"
            stderr.print "second"
            stdout.puts
            described_class.section_break(stdout)
            stdout.puts "third"
          end
        end

        expect(files.fetch(0).read).to eq("first\nsecond\n\nthird\n")
      end

      it "ignores the other stream's output when it is written elsewhere" do
        with_stream(files.fetch(0)) do |stdout|
          with_stream(files.fetch(1)) do |stderr|
            stdout.puts "first"
            stderr.puts "warning\n\n"
            described_class.section_break(stdout)
            stdout.puts "second"
            described_class.section_break(stderr)
            stderr.puts "error"
          end
        end

        expect(files.map(&:read)).to eq(["first\n\nsecond\n", "warning\n\nerror\n"])
      end

      it "expects earlier output on a stream that is reopened onto the other one" do
        with_stream(files.fetch(0)) do |stdout|
          with_stream(files.fetch(1)) do |stderr|
            stdout.puts "first"
            stdout.reopen(stderr)
            described_class.section_break(stdout)
            stdout.puts "second"
            described_class.section_break(stdout)
            described_class.section_break(stdout)
            stdout.puts "third"
          end
        end

        expect(files.map(&:read)).to eq(["first\n", "\nsecond\n\nthird\n"])
      end
    end
  end

  describe "#pretty_installed" do
    subject(:pretty_installed_output) { described_class.pretty_installed("foo") }

    context "when $stdout is a TTY" do
      before { allow($stdout).to receive(:tty?).and_return(true) }

      context "with HOMEBREW_NO_EMOJI unset" do
        it "returns a string with a colored checkmark" do
          expect(pretty_installed_output)
            .to match(/#{esc 1}foo #{esc 32}✔#{esc 0}/)
        end
      end

      context "with HOMEBREW_NO_EMOJI set" do
        before { ENV["HOMEBREW_NO_EMOJI"] = "1" }

        it "returns a string with colored info" do
          expect(pretty_installed_output)
            .to match(/#{esc 1}foo \(installed\)#{esc 0}/)
        end
      end
    end

    context "when $stdout is not a TTY" do
      before { allow($stdout).to receive(:tty?).and_return(false) }

      it "returns plain text" do
        expect(pretty_installed_output).to eq("foo")
      end
    end
  end

  describe "#pretty_upgradable" do
    context "when $stdout is a TTY" do
      before { allow($stdout).to receive(:tty?).and_return(true) }

      it "returns a bold string with a colored up arrow by default" do
        expect(described_class.pretty_upgradable("foo")).to match(/#{esc 1}foo #{esc 32}↑#{esc 0}/)
      end

      it "omits the bold escape when bold is false" do
        expect(described_class.pretty_upgradable("foo", bold: false)).to match(/\Afoo #{esc 32}↑#{esc 0}/)
      end
    end

    context "when $stdout is not a TTY" do
      before { allow($stdout).to receive(:tty?).and_return(false) }

      it "returns plain text" do
        expect(described_class.pretty_upgradable("foo", bold: false)).to eq("foo")
      end
    end
  end

  describe "#pretty_uninstalled" do
    subject(:pretty_uninstalled_output) { described_class.pretty_uninstalled("foo") }

    context "when $stdout is a TTY" do
      before { allow($stdout).to receive(:tty?).and_return(true) }

      context "with HOMEBREW_NO_EMOJI unset" do
        it "returns a string with a red cross" do
          expect(pretty_uninstalled_output)
            .to match(/#{esc 1}foo #{esc 31}✘#{esc 0}/)
        end
      end

      context "with HOMEBREW_NO_EMOJI set" do
        before { ENV["HOMEBREW_NO_EMOJI"] = "1" }

        it "returns a string with colored info" do
          expect(pretty_uninstalled_output)
            .to match(/#{esc 1}foo \(uninstalled\)#{esc 0}/)
        end
      end
    end

    context "when $stdout is not a TTY" do
      before { allow($stdout).to receive(:tty?).and_return(false) }

      it "returns plain text" do
        expect(pretty_uninstalled_output).to eq("foo")
      end
    end
  end

  describe "#pretty_cannot_install" do
    subject(:pretty_cannot_install_output) { described_class.pretty_cannot_install("foo") }

    context "when $stdout is a TTY" do
      before { allow($stdout).to receive(:tty?).and_return(true) }

      context "with HOMEBREW_NO_EMOJI unset" do
        it "returns a string with a red ⊘ symbol" do
          expect(pretty_cannot_install_output)
            .to match(/#{esc 1}foo #{esc 31}⊘#{esc 0}/)
        end
      end

      context "with HOMEBREW_NO_EMOJI set" do
        before { ENV["HOMEBREW_NO_EMOJI"] = "1" }

        it "returns a string with colored info" do
          expect(pretty_cannot_install_output)
            .to match(/#{esc 1}foo \(can't be installed\)#{esc 0}/)
        end
      end
    end

    context "when $stdout is not a TTY" do
      before { allow($stdout).to receive(:tty?).and_return(false) }

      it "returns plain text" do
        expect(pretty_cannot_install_output).to eq("foo")
      end
    end
  end

  describe "#pretty_unmarked" do
    context "when $stdout is a TTY" do
      before { allow($stdout).to receive(:tty?).and_return(true) }

      it "returns a bold string" do
        expect(described_class.pretty_unmarked("foo")).to match(/\A#{esc 1}foo#{esc 0}\z/)
      end
    end

    context "when $stdout is not a TTY" do
      before { allow($stdout).to receive(:tty?).and_return(false) }

      it "returns plain text" do
        expect(described_class.pretty_unmarked("foo")).to eq("foo")
      end
    end
  end

  describe "#pretty_install_status" do
    before { allow($stdout).to receive(:tty?).and_return(true) }

    it "bolds an uninstalled string when bold is true" do
      expect(described_class.pretty_install_status("foo", installed: false, mark_uninstalled: false, bold: true))
        .to match(/\A#{esc 1}foo#{esc 0}\z/)
    end

    it "leaves an uninstalled string plain when bold is unset" do
      expect(described_class.pretty_install_status("foo", installed: false, mark_uninstalled: false)).to eq("foo")
    end

    it "bolds an installed entry when bold is unset" do
      expect(described_class.pretty_install_status("foo", installed: true, outdated: true))
        .to match(/\A#{esc 1}foo #{esc 32}↑#{esc 0}/)
    end

    it "omits the bold escape on every entry when bold is false" do
      expect(described_class.pretty_install_status("foo", installed: true, outdated: true, bold: false))
        .to match(/\Afoo #{esc 32}↑#{esc 0}/)
    end

    it "marks an uninstalled entry expected to be installed with a red cross" do
      expect(described_class.pretty_install_status("foo", installed: false, mark_uninstalled: true))
        .to match(/\Afoo #{esc 31}✘#{esc 0}\z/)
    end

    it "annotates an uninstalled disabled entry with `(disabled)`" do
      expect(described_class.pretty_install_status("foo", installed: false, disabled: true, mark_uninstalled: false))
        .to match(/\Afoo #{esc 31}\(disabled\)#{esc 0}\z/)
    end

    it "marks an uninstalled entry that cannot be installed with a red ⊘" do
      expect(described_class.pretty_install_status("foo", installed: false, can_install: false))
        .to match(/\Afoo #{esc 31}⊘#{esc 0}\z/)
    end

    it "marks a disabled uninstalled entry that cannot be installed with ⊘ and (disabled)" do
      status = described_class.pretty_install_status(
        "foo",
        installed:   false,
        disabled:    true,
        can_install: false,
      )
      expect(status).to match(/\Afoo #{esc 31}⊘#{esc 0} #{esc 31}\(disabled\)#{esc 0}\z/)
    end

    it "marks an incompatible uninstalled entry that cannot be installed with ⊘ and (incompatible)" do
      status = described_class.pretty_install_status(
        "foo",
        installed:    false,
        incompatible: true,
        can_install:  false,
      )
      expect(status).to match(/\Afoo #{esc 31}⊘#{esc 0} #{esc 31}\(incompatible\)#{esc 0}\z/)
    end

    it "annotates a deprecated incompatible entry with `(incompatible)`, since it can't be installed" do
      status = described_class.pretty_install_status(
        "foo",
        installed:        false,
        deprecated:       true,
        incompatible:     true,
        mark_uninstalled: false,
      )
      expect(status).to match(/\Afoo #{esc 31}\(incompatible\)#{esc 0}\z/)
    end

    it "keeps a disabled installed entry marked as installed" do
      expect(described_class.pretty_install_status("foo", installed: true, disabled: true))
        .to match(/foo #{esc 32}✔#{esc 0} #{esc 31}\(disabled\)#{esc 0}\z/)
    end

    it "keeps a removed installed entry marked as installed" do
      expect(described_class.pretty_install_status("foo", installed: true, removed: true))
        .to match(/foo #{esc 32}✔#{esc 0} #{esc 33}\(removed from tap\)#{esc 0}\z/)
    end
  end

  describe "#pretty_deprecated" do
    subject(:pretty_deprecated_output) { described_class.pretty_deprecated("foo") }

    context "when $stdout is a TTY" do
      before { allow($stdout).to receive(:tty?).and_return(true) }

      it "returns a string with a colored (deprecated) label" do
        expect(pretty_deprecated_output)
          .to match(/foo #{esc 33}\(deprecated\)#{esc 0}/)
      end
    end

    context "when $stdout is not a TTY" do
      before { allow($stdout).to receive(:tty?).and_return(false) }

      it "returns plain text" do
        expect(pretty_deprecated_output).to eq("foo")
      end
    end
  end

  describe "#pretty_disabled" do
    subject(:pretty_disabled_output) { described_class.pretty_disabled("foo") }

    context "when $stdout is a TTY" do
      before { allow($stdout).to receive(:tty?).and_return(true) }

      it "returns a string with a colored (disabled) label" do
        expect(pretty_disabled_output)
          .to match(/foo #{esc 31}\(disabled\)#{esc 0}/)
      end
    end

    context "when $stdout is not a TTY" do
      before { allow($stdout).to receive(:tty?).and_return(false) }

      it "returns plain text" do
        expect(pretty_disabled_output).to eq("foo")
      end
    end
  end

  describe "#pretty_removed" do
    subject(:pretty_removed_output) { described_class.pretty_removed("foo") }

    context "when $stdout is a TTY" do
      before { allow($stdout).to receive(:tty?).and_return(true) }

      it "returns a string with a colored (removed from tap) label" do
        expect(pretty_removed_output)
          .to match(/foo #{esc 33}\(removed from tap\)#{esc 0}/)
      end
    end

    context "when $stdout is not a TTY" do
      before { allow($stdout).to receive(:tty?).and_return(false) }

      it "returns plain text" do
        expect(pretty_removed_output).to eq("foo")
      end
    end
  end

  describe "#pretty_duration" do
    it "converts seconds to a human-readable string" do
      expect(described_class.pretty_duration(1)).to eq("1 second")
      expect(described_class.pretty_duration(2.5)).to eq("2 seconds")
      expect(described_class.pretty_duration(42)).to eq("42 seconds")
      expect(described_class.pretty_duration(240)).to eq("4 minutes")
      expect(described_class.pretty_duration(252.45)).to eq("4 minutes 12 seconds")
      expect(described_class.pretty_duration(300)).to eq("5 minutes")
      expect(described_class.pretty_duration(365)).to eq("6 minutes")
      expect(described_class.pretty_duration(3600)).to eq("1 hour")
      expect(described_class.pretty_duration(3660)).to eq("1 hour 1 minute")
      expect(described_class.pretty_duration(73_085)).to eq("20 hours 18 minutes")
    end
  end

  describe "#ofail" do
    it "sets Homebrew.failed to true" do
      expect do
        described_class.ofail "foo"
      end.to output("Error: foo\n").to_stderr

      expect(Homebrew).to have_failed
    end
  end

  describe "#opoo_without_github_actions_annotation" do
    it "prints a warning without a GitHub Actions annotation" do
      with_env(GITHUB_ACTIONS: "true") do
        expect(GitHub::Actions).not_to receive(:puts_annotation_if_env_set!)

        expect do
          described_class.opoo_without_github_actions_annotation "foo"
        end.to output("Warning: foo\n").to_stderr
      end
    end
  end

  describe "#odie" do
    it "exits with 1" do
      expect do
        described_class.odie "foo"
      end.to output("Error: foo\n").to_stderr.and raise_error SystemExit
    end
  end

  describe "#odeprecated" do
    context "when deprecations are warnings" do
      before do
        Homebrew.raise_deprecation_exceptions = false
        ENV.delete("HOMEBREW_DEVELOPER")
      end

      it "warns once across receivers and backtraces" do
        expect do
          2.times do |i|
            Class.new { include Utils::Output::Mixin }
                 .new
                 .odeprecated("method", caller: ["formula.rb:12", "caller.rb:#{i}"])
          end
        end.to output("Warning: Calling method is deprecated! There is no replacement.\n").to_stderr
      end

      it "warns for each distinct tap location" do
        expect(described_class).to receive(:opoo).exactly(3).times

        %w[foo.rb:6 foo.rb:8 bar.rb:6].each do |location|
          2.times do
            described_class.odeprecated(
              "method", caller: ["#{HOMEBREW_LIBRARY}/Taps/playbrew/homebrew-play/Casks/#{location}"]
            )
          end
        end
      end

      it "does not cache warnings suppressed during auditing" do
        allow(Homebrew).to receive(:auditing?).and_return(true, false)

        expect do
          2.times { described_class.odeprecated("method", caller: ["formula.rb:12"]) }
        end.to output("Warning: Calling method is deprecated! There is no replacement.\n").to_stderr
      end

      it "raises after a warning when deprecation exceptions are enabled" do
        allow(described_class).to receive(:opoo)
        described_class.odeprecated("method", caller: ["formula.rb:12"])
        Homebrew.raise_deprecation_exceptions = true

        expect { described_class.odeprecated("method", caller: ["formula.rb:12"]) }
          .to raise_error(MethodDeprecatedError)
      end
    end

    it "raises on repeated calls to disabled methods" do
      expect do
        described_class.odisabled("method", caller: ["formula.rb:12"])
      rescue MethodDeprecatedError
        described_class.odisabled("method", caller: ["formula.rb:12"])
      end.to raise_error(MethodDeprecatedError)
    end

    it "annotates deprecations that are not ignored" do
      ENV["GITHUB_ACTIONS"] = "true"
      ENV.delete("HOMEBREW_TESTS")

      expect do
        described_class.odeprecated("method", "replacement", caller: ["formula.rb:12"])
      end.to output(
        /\A::error(?: [^\r\n]*)?::Calling method is deprecated! Use replacement instead\.\n\z/,
      ).to_stderr.and raise_error(MethodDeprecatedError, "Calling method is deprecated! Use replacement instead.")
    end

    it "preserves the backtrace without consulting a rejecting handler twice" do
      require "ignorable"

      errors = []
      raised = nil
      begin
        Ignorable.hook_raise(on_ignorable: lambda { |error|
          errors << error
          :raise
        }) do
          described_class.odeprecated("method", "replacement", caller: ["formula.rb:12"])
        end
      rescue MethodDeprecatedError => e
        raised = e
      end
      expect([raised&.backtrace, errors]).to match [["formula.rb:12"], [equal(raised)]]
    end

    it "raises a MethodDeprecatedError with the third-party tap destination on Tier 3" do
      require "diagnostic"
      allow(Homebrew::Diagnostic).to receive(:support_tier).and_return(3)
      allow(OS).to receive(:third_party_homebrew).and_return(nil)
      stub_const("OS::ISSUES_URL", "https://docs.brew.sh/Troubleshooting")
      ENV.delete("HOMEBREW_DEVELOPER")
      expect do
        described_class.odeprecated(
          "method", "replacement",
          caller:  ["#{HOMEBREW_LIBRARY}/Taps/playbrew/homebrew-play/"],
          disable: true
        )
      end.to raise_error(
        MethodDeprecatedError,
        %r{method.*replacement.*playbrew/homebrew-play.*/Taps/playbrew/homebrew-play/}m,
      )
    end
  end
end
