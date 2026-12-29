# typed: true
# frozen_string_literal: true

require "utils/output"
require "utils/github/actions"

RSpec.describe Utils::Output do
  def esc(code)
    /(?:\e\[\d+m)*\e\[#{code}m/
  end

  describe ".progress_stream" do
    it "returns stdout when stdout is a TTY" do
      allow($stdout).to receive(:tty?).and_return(true)

      expect(described_class.progress_stream).to equal($stdout)
    end

    it "returns stderr when stdout is not a TTY" do
      allow($stdout).to receive(:tty?).and_return(false)

      expect(described_class.progress_stream).to equal($stderr)
    end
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

    it "points Homebrew issues to the troubleshooting guide" do
      expect(described_class.issue_reporting_message(:homebrew))
        .to eq("Before reporting this issue, read:\n  https://docs.brew.sh/Troubleshooting")
    end

    it "points other issues to the given URL" do
      expect(described_class.issue_reporting_message("https://github.com/example/tools/issues"))
        .to eq("If reporting this issue, use:\n  https://github.com/example/tools/issues")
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

  describe "#opoo_outside_github_actions" do
    it "prints the warning when not on GitHub Actions" do
      ENV.delete("GITHUB_ACTIONS")

      expect { described_class.opoo_outside_github_actions("foo") }.to output("Warning: foo\n").to_stderr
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

  test_each_hash({
    pretty_installed:      [32, "✔", "installed"],
    pretty_uninstalled:    [31, "✘", "uninstalled"],
    pretty_cannot_install: [31, "⊘", "can't be installed"],
    pretty_warning:        [33, "⚠", "warning"],
  }) do |formatter, (colour, marker, label)|
    describe "##{formatter}" do
      context "when $stdout is a TTY" do
        before { allow($stdout).to receive(:tty?).and_return(true) }

        it "marks the name with #{marker}" do
          expect(described_class.public_send(formatter, "foo")).to match(/#{esc 1}foo #{esc colour}#{marker}#{esc 0}/)
        end

        it "uses the label #{label.inspect} when emoji are disabled" do
          ENV["HOMEBREW_NO_EMOJI"] = "1"

          expect(described_class.public_send(formatter, "foo")).to match(/#{esc 1}foo \(#{label}\)#{esc 0}/)
        end
      end

      context "when $stdout is not a TTY" do
        before { allow($stdout).to receive(:tty?).and_return(false) }

        it "returns the name as plain text" do
          expect(described_class.public_send(formatter, "foo")).to eq("foo")
        end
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
    it "converts seconds to a human-readable string", :aggregate_failures do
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
    it "sets Homebrew.failed to true", :aggregate_failures do
      expect do
        described_class.ofail "foo"
      end.to output("Error: foo\n").to_stderr

      expect(Homebrew).to have_failed
    end
  end

  describe "#opoo_without_github_actions_annotation" do
    it "prints a warning without a GitHub Actions annotation", :aggregate_failures do
      with_env(GITHUB_ACTIONS: "true") do
        expect(GitHub::Actions).not_to receive(:puts_annotation_if_env_set!)

        expect { described_class.opoo_without_github_actions_annotation "foo" }.to output("Warning: foo\n").to_stderr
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
    shared_context "when deprecations are warnings" do
      before do
        Homebrew.raise_deprecation_exceptions = false
        ENV.delete("HOMEBREW_DEVELOPER")
      end
    end

    context "when deprecations are warnings" do
      include_context "when deprecations are warnings"

      it "warns for each distinct tap location" do
        expect(described_class).to receive(:opoo).exactly(3).times
        %w[foo.rb:6 foo.rb:8 bar.rb:6].each do |location|
          caller = ["#{HOMEBREW_LIBRARY}/Taps/playbrew/homebrew-play/Casks/#{location}"]
          2.times { described_class.odeprecated("method", caller:) }
        end
      end

      it "does not cache warnings suppressed during auditing" do
        allow(Homebrew).to receive(:auditing?).and_return(true, false)

        expect do
          2.times { described_class.odeprecated("method", caller: ["formula.rb:12"]) }
        end.to output("Warning: Calling method is deprecated. There is no replacement.\n").to_stderr
      end

      it "raises after a warning when deprecation exceptions are enabled" do
        allow(described_class).to receive(:opoo)
        described_class.odeprecated("method", caller: ["formula.rb:12"])
        Homebrew.raise_deprecation_exceptions = true

        expect { described_class.odeprecated("method", caller: ["formula.rb:12"]) }
          .to raise_error(MethodDeprecatedError)
      end

      it "says when the method will be disabled" do
        expect { described_class.odeprecated("method", disable_on: Time.new(2999, 1, 1), caller: ["formula.rb:12"]) }
          .to output("Warning: Calling method is deprecated and will be disabled on 2999-01-01. " \
                     "There is no replacement.\n").to_stderr
      end

      it "disables the method once its disable date has passed" do
        expect { described_class.odeprecated("method", disable_on: Time.new(2020, 1, 1), caller: ["formula.rb:12"]) }
          .to raise_error(MethodDeprecatedError, "Calling method is disabled. There is no replacement.")
      end
    end

    context "when deprecations are warnings with different receivers" do
      subject(:deprecate) do
        2.times do |i|
          Class.new { include Utils::Output::Mixin }
               .new
               .odeprecated("method", caller: ["formula.rb:12", "caller.rb:#{i}"])
        end
      end

      include_context "when deprecations are warnings"

      it "warns once" do
        expect do
          deprecate
        end.to output("Warning: Calling method is deprecated. There is no replacement.\n").to_stderr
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

      expect { described_class.odeprecated("method", "replacement", caller: ["formula.rb:12"]) }.to output(
        /\A::error(?: [^\r\n]*)?::Calling method is deprecated\. Use replacement instead\.\n\z/,
      ).to_stderr.and raise_error(MethodDeprecatedError, "Calling method is deprecated. Use replacement instead.")
    end

    context "with a deprecated method and an explicit backtrace" do
      let(:raised_error) do
        require "ignorable"

        errors = []
        raised = nil
        begin
          Ignorable.hook_raise(on_ignorable: lambda { |error|
            errors << error
            :raise
          }) { described_class.odeprecated("method", "replacement", caller: ["formula.rb:12"]) }
        rescue MethodDeprecatedError => e
          raised = e
        end
        [raised, errors]
      end

      it "preserves the backtrace and reports the error" do
        raised, errors = raised_error
        expect([raised&.backtrace, errors]).to match [["formula.rb:12"], [equal(raised)]]
      end
    end

    context "with the third-party tap destination on Tier 3" do
      let(:deprecation) do
        require "diagnostic"
        allow(Homebrew::Diagnostic).to receive(:support_tier).and_return(3)
        allow(OS).to receive(:third_party_homebrew).and_return(nil)
        stub_const("OS::ISSUES_URL", "https://docs.brew.sh/Troubleshooting")
        ENV.delete("HOMEBREW_DEVELOPER")
        described_class.odeprecated(
          "method", "replacement",
          caller:  ["#{HOMEBREW_LIBRARY}/Taps/playbrew/homebrew-play/"],
          disable: true
        )
      end

      it "raises a MethodDeprecatedError" do
        expect { deprecation }.to raise_error(
          MethodDeprecatedError,
          %r{method.*replacement.*playbrew/homebrew-play.*/Taps/playbrew/homebrew-play/}m,
        )
      end
    end
  end
end
