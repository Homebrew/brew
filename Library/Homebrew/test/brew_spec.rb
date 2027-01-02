# typed: strict
# frozen_string_literal: true

RSpec.describe "brew.rb", :integration_test, type: :system do
  sig { returns(Pathname) }
  let(:command_directory) { mktmpdir }

  # Runs `source` as the external Ruby command `brew entry-point-test`.
  sig { params(source: String, args: String, env: T::Hash[String, T.nilable(String)]).returns(Process::Status) }
  def brew_external_ruby_command(source, *args, env: {})
    command = command_directory/"brew-entry-point-test.rb"
    command.write(source)
    FileUtils.chmod "+x", command
    brew "entry-point-test", *args, env.merge("PATH" => command_directory.to_s)
  end

  # Runs the entry point through a driver that records its coverage before `exec` replaces the process.
  sig { params(args: String, env: T::Hash[String, T.nilable(String)]).returns([String, String, Process::Status]) }
  def brew_until_exec(*args, env: {})
    ruby_script(TEST_FIXTURE_DIR/"scripts/coverage_before_exit.rb", (HOMEBREW_LIBRARY_PATH/"brew.rb").to_s, *args,
                env: { "HOMEBREW_TEST_TMPDIR" => TEST_TMPDIR }.merge(env))
  end

  it "refuses to be loaded with `require`", :aggregate_failures do
    stdout, stderr, status = ruby_script(TEST_FIXTURE_DIR/"scripts/require_brew.rb")

    expect(stderr).to include("#{HOMEBREW_LIBRARY_PATH}/brew.rb must not be loaded via `require`. (RuntimeError)")
    expect([stdout, status.exitstatus]).to eq(["", 1])
  end

  it "writes the timings of its phases to the `HOMEBREW_PHASE_TIMINGS` file", :aggregate_failures do
    timings = mktmpdir/"timings.json"

    expect { brew "--cache", "HOMEBREW_PHASE_TIMINGS" => timings.to_s }
      .to output("#{HOMEBREW_CACHE}\n").to_stdout
      .and not_to_output.to_stderr
      .and be_a_success
    report = JSON.parse(timings.read)
    expect(report.fetch("command")).to eq(["--cache"])
    expect(report.fetch("events").map { |event| event.fetch("phase") })
      .to start_with("startup", "cli_parse", "command_load")
  end

  it "profiles the whole command with StackProf when `HOMEBREW_STACKPROF` is set" do
    # Stands in for the `stackprof` gem, which only `brew prof --stackprof` installs.
    library = mktmpdir
    (library/"stackprof.rb").write <<~'RUBY'
      module StackProf
        def self.start(mode:, raw:) = warn("StackProf.start mode=#{mode} raw=#{raw}")
        def self.stop = warn("StackProf.stop")
        def self.results(path) = warn("StackProf.results #{path}")
      end
    RUBY
    profiler_calls = <<~EOS
      StackProf.start mode=wall raw=true
      StackProf.stop
      StackProf.results prof/stackprof.dump
    EOS

    expect { brew "--cache", "HOMEBREW_STACKPROF" => "1", "RUBYLIB" => library.to_s }
      .to output("#{HOMEBREW_CACHE}\n").to_stdout
      .and output(profiler_calls).to_stderr
      .and be_a_success
  end

  it "prints the general help for a help flag that arrives without `HOMEBREW_HELP`" do
    expect { brew "--help" }
      .to output("#{HOMEBREW_HELP_MESSAGE}\n").to_stdout
      .and not_to_output.to_stderr
      .and be_a_success
  end

  it "runs a shell command again through `bin/brew`", :aggregate_failures do
    stdout, _, status = brew_until_exec("--repository")

    expect(stdout).to eq("#{HOMEBREW_LIBRARY_PATH.parent.parent}\n")
    expect(status).to be_a_success
  end

  it "rejects a tap command file that does not define a command" do
    tap_command = HOMEBREW_TAP_DIRECTORY/"homebrew/homebrew-foo/cmd/entry-point-test.rb"
    tap_command.dirname.mkpath
    FileUtils.touch tap_command
    FileUtils.chmod "+x", tap_command

    expect { brew "entry-point-test" }
      .to output("Error: Unknown command: brew entry-point-test\n").to_stderr
      .and not_to_output.to_stdout
      .and be_a_failure
  end

  it "runs an external command with the Homebrew cache and library paths in its environment" do
    command = command_directory/"brew-entry-point-test"
    command.write <<~SH
      #!/bin/sh
      echo "$HOMEBREW_CACHE $HOMEBREW_LIBRARY_PATH $*"
    SH
    FileUtils.chmod "+x", command
    path = "#{command_directory}#{File::PATH_SEPARATOR}#{ENV.fetch("PATH")}"

    stdout, stderr, status = brew_until_exec("entry-point-test", "argument", env: { "HOMEBREW_PATH" => path })

    expect([stdout, stderr, status.success?])
      .to eq(["#{HOMEBREW_CACHE} #{HOMEBREW_LIBRARY_PATH} argument\n", "", true])
  end

  it "suggests similar commands for an unknown command" do
    expect { brew "doctr" }
      .to output(/^Error: Invalid usage: Unknown command: brew doctr\nDid you mean doctor/).to_stderr
      .and not_to_output.to_stdout
      .and be_a_failure
  end

  it "shows where a command exited when debugging", :aggregate_failures do
    exit_status = 2

    expect { expect(brew_external_ruby_command("exit #{exit_status}\n", "--debug").exitstatus).to eq(exit_status) }
      .to output(/\AError: Kernel\.exit\n.*brew-entry-point-test\.rb:1:in /).to_stderr
      .and not_to_output.to_stdout
  end

  it "exits with the interrupt status when interrupted", :aggregate_failures do
    interrupt_itself = "Process.kill(\"INT\", Process.pid)\nsleep 10\n"
    interrupted_exit_status = 128 + Signal.list.fetch("INT")

    expect { expect(brew_external_ruby_command(interrupt_itself).exitstatus).to eq(interrupted_exit_status) }
      .to output("\n").to_stderr
      .and not_to_output.to_stdout
  end

  it "reports a build error with the details of the formula" do
    # A patch with the wrong strip level fails to apply.
    patch = TEST_FIXTURE_DIR/"patches/noop-a.diff"
    setup_test_formula "testball", <<~RUBY
      patch :p0 do
        url "file://#{patch}"
        sha256 "#{patch.sha256}"
      end
    RUBY
    offline = { "HOMEBREW_NO_ANALYTICS" => "1", "HOMEBREW_NO_BUILD_ERROR_ISSUES" => "1" }

    expect { brew "unpack", "--patch", "--verbose", "testball", "--destdir=#{mktmpdir}", offline }
      .to output(%r{^==> Formula\nPath: .*/testball\.rb\n==> Configuration\n}).to_stdout
      .and output(/^Error: testball 0\.1 did not build$/).to_stderr
      .and be_a_failure
  end

  it "prints the backtrace of an error when debugging" do
    expect { brew_external_ruby_command("raise \"entry point failure\"\n", "--debug") }
      .to output(/\AError: entry point failure\n.*brew-entry-point-test\.rb:1:in /).to_stderr
      .and not_to_output.to_stdout
      .and be_a_failure
  end

  it "prints the backtrace of an unexpected error and asks for an update before it is reported" do
    unexpected_error = "raise TypeError, \"entry point failure\"\n"
    # Unsupported configurations are told not to report the error at all.
    update_or_support_hint =
      /^Automatic updates are off and you have not updated today\.$|o not file .*issues|third-party provider/

    expect { brew_external_ruby_command(unexpected_error, env: { "HOMEBREW_NO_AUTO_UPDATE" => "1" }) }
      .to output(
        match(/\AError: entry point failure\n.*brew-entry-point-test\.rb:1:in /).and(match(update_or_support_hint)),
      ).to_stderr
      .and not_to_output.to_stdout
      .and be_a_failure
  end

  it "reports a disabled method without a backtrace" do
    disabled_method = "Utils::Output.odisabled \"entry_point_test\"\n"

    expect { brew_external_ruby_command(disabled_method, env: { "HOMEBREW_NO_AUTO_UPDATE" => nil }) }
      .to output(
        start_with("Error: Calling entry_point_test is disabled. There is no replacement.\n")
          .and(exclude("brew-entry-point-test.rb"))
          .and(exclude("Automatic updates are off")),
      ).to_stderr
      .and not_to_output.to_stdout
      .and be_a_failure
  end
end
