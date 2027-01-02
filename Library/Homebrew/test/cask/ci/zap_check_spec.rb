# typed: strict
# frozen_string_literal: true

require "cask/cask"
require "cask/ci/zap_check"

RSpec.describe Cask::CI::ZapCheck do
  before { ENV.delete("GITHUB_STEP_SUMMARY") }

  it "keeps the selected tap source when generating zap directives" do
    path = CoreCaskTap.instance.new_cask_path("zap-source")
    path.dirname.mkpath
    path.write 'cask "zap-source" do; version "1.0"; end'
    allow(described_class).to receive(:exercise)
    result = instance_double(SystemCommand::Result, success?: true, stdout: "zap :not_required")
    expect(described_class).to receive(:generate_zap).with(path.to_s).and_return(result)

    described_class.run(path.to_s)
  end

  it "selects the explicit tap-source mode in the zap subprocess" do
    ENV["HOME"] = mktmpdir.to_s
    expect(described_class).to receive(:system_command)
      .with(ENV.fetch("HOMEBREW_BREW_FILE"), args: ["generate-zap", "--tap-source", "Casks/example.rb"],
            env: { "HOME" => Dir.home(ENV.fetch("USER")) },
            print_stderr: false, timeout: Cask::CI::ZapCheck::GENERATE_ZAP_TIMEOUT)
      .and_return(instance_double(SystemCommand::Result))

    described_class.generate_zap("Casks/example.rb")
  end

  it "recognises paths covered by zap directives" do
    cask = Cask::Cask.new("cask-ci-test") do
      zap trash: [
            "~/Library/Application Support/Cask CI Test",
            "~/Library/Preferences/*.plist",
          ],
          rmdir: "~/Library/Caches/Cask CI Test"
    end
    generated_paths = [
      "~/Library/Application Support/Cask CI Test",
      "~/Library/Application Support/Cask CI Test/State",
      "~/Library/Preferences/com.example.cask-ci-test.plist",
      "~/Library/Caches/Cask CI Test",
      "~/Library/Caches/Cask CI Test/State",
      "~/Library/Logs/Cask CI Test.log",
    ]

    expect(described_class.reject_covered(cask, generated_paths)).to eq([
      "~/Library/Caches/Cask CI Test/State",
      "~/Library/Logs/Cask CI Test.log",
    ])
  end

  it "matches descendants case-insensitively" do
    expect(described_class.descendant?("~/library/test/State", of: "~/Library/Test")).to be true
  end

  it "matches generated wildcard paths against literal directives" do
    expect(described_class.covers?("~/Library/Test/1234", "~/Library/Test/*")).to be true
  end

  it "escapes application paths for process matching" do
    app = Pathname("/Applications/Cask CI (Test).app")

    expect(described_class.process_pattern(app)).to eq("^/Applications/Cask\\ CI\\ \\(Test\\)\\.app/")
  end

  it "returns immediately when a condition is met" do
    expect(described_class.wait_until(1) { true }).to be true
  end

  it "reports findings without failing the command" do
    expect do
      described_class.report("Casks/cask-ci-test.rb", "Possible missing paths:", "~/Library/Cask CI Test")
    end.not_to change(Homebrew, :failed?)
  end

  it "appends findings to the step summary" do
    path = mktmpdir
    summary = path/"summary.md"
    ENV["GITHUB_STEP_SUMMARY"] = summary.to_s

    described_class.report("Casks/cask-ci-test.rb", "Possible missing paths:", "~/Library/Cask CI Test")

    expect(summary.read).to include("## Possible missing zap paths", "~/Library/Cask CI Test")
  end

  sig { returns(Pathname) }
  def app = Pathname("/Applications/Zap Source.app")

  describe "::run" do
    # Loads a cask without installed apps, so that nothing is launched.
    sig { params(stdout: String, stderr: String, success: T::Boolean).void }
    def stub_generate_zap(stdout: "", stderr: "", success: true)
      cask = Cask::Cask.new("zap-source") do
        zap trash: "~/Library/Application Support/Zap Source"
      end
      allow(Cask::CaskLoader).to receive(:load).with("zap-source").and_return(cask)
      allow(described_class).to receive(:system_command)
        .with(ENV.fetch("HOMEBREW_BREW_FILE"), hash_including(args: ["generate-zap", "zap-source"]))
        .and_return(instance_double(SystemCommand::Result, success?: success, stdout:, stderr:))
    end

    it "checks a cask given by its token" do
      stub_generate_zap(stdout: "zap :not_required")

      expect { described_class.run("zap-source") }
        .to output("brew generate-zap found no leftover files for zap-source.\n").to_stdout
    end

    it "reports when generating zap directives times out" do
      stub_generate_zap
      allow(described_class).to receive(:system_command).and_raise(Timeout::Error)

      expect { described_class.run("zap-source") }.to output(
        /^::warning file=zap-source,.*`zap-source`:%0A`brew generate-zap` timed out after 300 seconds\.$/,
      ).to_stdout
    end

    it "reports the error when generating zap directives fails" do
      stub_generate_zap(stderr: "\e[31mError:\e[0m Cask 'zap-source' is not installed.", success: false)

      expect { described_class.run("zap-source") }.to output(
        /Unable to check `zap-source` with `brew generate-zap`:%0AError: Cask 'zap-source' is not installed\.$/,
      ).to_stdout
    end

    it "prints the generated stanza when the existing zap stanza covers all of its paths" do
      stanza = 'zap trash: "~/Library/Application Support/Zap Source"'
      stub_generate_zap(stdout: "==> Generating zap\n#{stanza}\n")

      expect { described_class.run("zap-source") }.to output(<<~EOS).to_stdout
        Stanza generated by brew generate-zap:
        #{stanza}

        All 1 generated paths are covered by the existing zap stanza.
      EOS
    end

    it "reports generated paths that the existing zap stanza does not cover" do
      stub_generate_zap(stdout: <<~EOS)
        zap trash: [
          "~/Library/Application Support/Zap Source",
          "~/Library/Caches/Zap Source",
        ]
      EOS

      expect { described_class.run("zap-source") }.to output(
        %r{found paths not covered by the current `zap` stanza of `zap-source`:%0A~/Library/Caches/Zap Source$},
      ).to_stdout
    end
  end

  describe "::exercise" do
    before { allow(described_class).to receive(:sleep) }

    it "does nothing without apps" do
      expect(described_class).not_to receive(:system_command)

      described_class.exercise([])
    end

    it "clears quarantine, launches and then quits each app", :aggregate_failures do
      still_running = [true, false]
      commands = T.let([], T::Array[String])
      allow(described_class).to receive(:system_command) do |executable|
        commands << executable
        instance_double(SystemCommand::Result, success?: executable != "/usr/bin/pgrep" || still_running.shift)
      end

      expect { described_class.exercise([app]) }.not_to output.to_stdout
      expect(commands).to eq(%w[/usr/bin/xattr /usr/bin/open /usr/bin/pgrep osascript /usr/bin/pgrep])
    end

    it "warns about apps that are not running once the launch timeout has elapsed" do
      stub_const("#{described_class}::LAUNCH_TIMEOUT", 0)
      allow(described_class).to receive(:system_command) do |executable|
        instance_double(SystemCommand::Result, success?: executable != "/usr/bin/pgrep")
      end

      expect { described_class.exercise([app]) }
        .to output("Warning: #{app} was not running after 0 seconds.\n").to_stdout
    end
  end

  describe "::launch" do
    it "opens the app in the background" do
      expect(described_class).to receive(:system_command)
        .with("/usr/bin/open", args: ["-g", app.to_s], print_stderr: false, timeout: 15)
        .and_return(instance_double(SystemCommand::Result, success?: true))

      described_class.launch(app)
    end

    it "warns with the command's output when the app cannot be opened" do
      allow(described_class).to receive(:system_command).and_return(
        instance_double(SystemCommand::Result, success?: false, exit_status: 1, merged_output: "Unable to find app"),
      )

      expect { described_class.launch(app) }.to output(<<~EOS).to_stdout
        Warning: Failed to open #{app} (exit status: 1):
        Unable to find app
      EOS
    end

    it "warns when opening the app times out" do
      allow(described_class).to receive(:system_command).and_raise(Timeout::Error)

      expect { described_class.launch(app) }
        .to output("Warning: Timed out opening #{app} after 15 seconds.\n").to_stdout
    end
  end

  describe "::quit" do
    before { allow(described_class).to receive(:sleep) }

    it "asks each app to quit" do
      allow(described_class).to receive(:system_command)
        .and_return(instance_double(SystemCommand::Result, success?: false))

      expect(described_class).to receive(:system_command)
        .with("osascript", args:         ["-l", "JavaScript", "-e", a_string_including("app.quit()"), app.to_s],
                           print_stderr: false)
      described_class.quit([app])
    end

    it "leaves apps that ignore the request running and warns about them" do
      stub_const("#{described_class}::QUIT_TIMEOUT", 0)
      allow(described_class).to receive(:system_command)
        .and_return(instance_double(SystemCommand::Result, success?: true))

      expect { described_class.quit([app]) }
        .to output("Warning: #{app} did not quit when asked; leaving it running.\n").to_stdout
    end
  end

  describe "::running?" do
    it "looks for processes started from inside the app bundle", :aggregate_failures do
      expect(described_class).to receive(:system_command)
        .with("/usr/bin/pgrep", args: ["-f", "^/Applications/Zap\\ Source\\.app/"], print_stderr: false)
        .and_return(instance_double(SystemCommand::Result, success?: true))
      expect(described_class.running?(app)).to be true
    end
  end

  describe "::wait_until" do
    it "gives up once the timeout has elapsed" do
      expect(described_class.wait_until(0) { false }).to be false
    end

    it "polls until the condition is met", :aggregate_failures do
      attempts = 0

      expect(described_class).to receive(:sleep).with(0.5).once
      expect(described_class.wait_until(1) { (attempts += 1) > 1 }).to be true
    end
  end
end
