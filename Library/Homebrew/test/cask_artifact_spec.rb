# typed: strict
# frozen_string_literal: true

require "digest"
require "install_steps"
require "utils/socket"

RSpec.describe "cask_artifact.rb", :integration_test, type: :system do
  sig { returns(Pathname) }
  let(:directory) { mktmpdir }

  sig { params(steps: T::Hash[String, T.untyped]).returns(T::Hash[String, T.untyped]) }
  def install_steps(*steps)
    {
      "action"  => "install_steps",
      "context" => {
        "name"          => ["Worker Cask"],
        "token"         => "worker-cask",
        "arch"          => "arm64",
        "version"       => "1.2.3",
        "staged_path"   => (directory/"staged").to_s,
        "caskroom_path" => (directory/"caskroom").to_s,
        "home"          => (directory/"home").to_s,
        "temp"          => (directory/"temp").to_s,
        "config"        => JSON.generate(explicit: { appdir: (directory/"Applications").to_s }),
      },
      "phase"   => "install",
      "steps"   => steps,
    }
  end

  sig { params(path: String).returns(T::Hash[String, T.untyped]) }
  def touch_step(path)
    { "type" => "touch", "path" => { "base" => "staged_path", "path" => path } }
  end

  sig { returns(T::Hash[String, T.untyped]) }
  def privileged_step
    { "type" => "remove", "paths" => [{ "base" => "staged_path", "path" => "privileged" }], "sudo" => true }
  end

  sig { params(shell: String).returns(T::Hash[String, T.untyped]) }
  def completion(shell)
    {
      "shell"           => shell,
      "commands"        => [(directory/"tool").to_s, "completion"],
      "shell_parameter" => shell,
      "env"             => { "SHELL" => shell },
      "output_path"     => (directory/"completions/tool.#{shell}").to_s,
      "print_stderr"    => false,
    }
  end

  # Plays the parent's side of `Utils.safe_fork`: hands the worker its error pipe
  # (and, with `responses`, a message channel holding the parent's answers) and
  # returns the lines the worker sent to the parent and its exit status.
  # A worker that fails ends with `exit!`, which needs `hard_exit` to record coverage.
  sig {
    params(payload: T::Hash[String, T.untyped], checksum: T.nilable(String), responses: T.nilable(T::Array[String]),
           hard_exit: T::Boolean, env: T::Hash[String, T.nilable(String)])
      .returns([T::Array[T::Hash[String, T.untyped]], T.nilable(Integer)])
  }
  def run_worker(payload, checksum: nil, responses: nil, hard_exit: false, env: {})
    payload_json = JSON.generate(payload)
    (directory/"payload.json").write(payload_json)
    server = Utils::UNIXServerExt.new((directory/"socket").to_s)
    error_read, error_write = IO.pipe
    response_read, response_write = IO.pipe
    responses&.each { |response| response_write.puts response }
    response_write.close
    handshake = Thread.new do
      server.wait_readable
      socket = server.accept_nonblock
      socket.send_io(error_write)
      socket.send_io(response_read) if responses
      socket.close
    end
    messages = Thread.new { error_read.each_line.map { |line| JSON.parse(line) } }

    scripts = [HOMEBREW_LIBRARY_PATH/"cask_artifact.rb"]
    scripts.unshift(TEST_FIXTURE_DIR/"scripts/coverage_before_exit.rb") if hard_exit
    _, _, status = ruby_script(
      *scripts.map(&:to_s), (directory/"payload.json").to_s, checksum || Digest::SHA256.hexdigest(payload_json),
      env: { "HOMEBREW_ERROR_PIPE" => server.path, "HOMEBREW_CHILD_MESSAGE_CHANNEL" => ("1" if responses),
             "HOMEBREW_TEST_TMPDIR" => TEST_TMPDIR, **env }
    )
    # The worker has exited, so the handshake either finished or never started.
    handshake.kill
    error_write.close

    [messages.value, status.exitstatus]
  ensure
    [server, error_read, error_write, response_read].compact.each { |io| io.close unless io.closed? }
  end

  sig { params(message: T.untyped).returns(T::Array[T.untyped]) }
  def failure_with(message)
    [[a_hash_including("json_class" => "RuntimeError", "m" => message)], 1]
  end

  describe "install steps" do
    it "run with the payload's cask context and without sensitive environment variables" do
      result = run_worker(
        install_steps(
          {
            "type"    => "write",
            "path"    => { "base" => "home", "path" => "state" },
            "content" => "{{name}} {{token}} {{arch}} {{version}} {{caskroom_path}} {{temp}} {{appdir}}",
          },
          { "type"        => "run",
            "command"     => { "path" => "/usr/bin/env" },
            "stdout_path" => { "base" => "staged_path", "path" => "environment" } },
        ),
        env: { "HOMEBREW_GITHUB_API_TOKEN" => "secret" },
      )

      expect([result, (directory/"home/state").read,
              (directory/"staged/environment").read.lines(chomp: true).grep(/\A(TMPDIR|HOMEBREW_GITHUB_API_TOKEN)=/)])
        .to eq([[[], 0],
                "[\"Worker Cask\"] worker-cask arm64 1.2.3 " \
                "#{directory}/caskroom #{directory}/temp #{directory}/Applications",
                ["TMPDIR=#{HOMEBREW_TEMP}"]])
    end

    it "ask the parent to run privileged steps and continue once it confirms them" do
      (directory/"staged").mkpath
      FileUtils.touch directory/"staged/privileged"
      result = run_worker(install_steps(privileged_step, touch_step("after")),
                          responses: [Homebrew::InstallSteps::Runner::PRIVILEGED_STEP_SUCCEEDED])

      expect([result, (directory/"staged").children(false).map(&:to_s).sort]).to eq(
        [[[{ "type" => Homebrew::InstallSteps::Runner::PRIVILEGED_STEP_REQUEST, "index" => 0 }], 0],
         %w[after privileged]],
      )
    end

    it "stop when the parent does not confirm a privileged step" do
      messages, exitstatus = run_worker(install_steps(privileged_step, touch_step("after")),
                                        responses: [], hard_exit: true)

      expect([messages.drop(1), exitstatus, (directory/"staged/after").exist?])
        .to match([*failure_with("The parent process failed to run privileged cask install step 0."), false])
    end

    it "refuse privileged steps without a message channel to the parent" do
      expect(run_worker(install_steps(touch_step("before"), privileged_step), hard_exit: true))
        .to match(failure_with("Privileged cask install step 1 requires a parent message channel."))
    end
  end

  describe "generated completions" do
    before do
      (directory/"tool").write <<~SH
        #!/bin/sh
        [ "$2" = "$SHELL" ] || exit 1
        echo "$1 for $2"
      SH
      (directory/"tool").chmod 0755
    end

    it "are written to their output paths" do
      result = run_worker({ "action" => "generated_completions", "completions" => [completion("zsh")] })

      expect([result, (directory/"completions/tool.zsh").read]).to eq([[[], 0], "completion for zsh\n"])
    end

    it "are all attempted before reporting those that failed" do
      failing = completion("bash").merge("env" => { "SHELL" => "fish" })
      result = run_worker({ "action" => "generated_completions", "completions" => [failing, completion("zsh")] },
                          hard_exit: true)

      expect([result, (directory/"completions").children(false).map(&:to_s)]).to match(
        [failure_with(a_string_starting_with("Failed to generate bash completions from #{directory}/tool: ")),
         ["tool.zsh"]],
      )
    end
  end

  it "rejects a payload that does not match its checksum" do
    expect(run_worker(install_steps(touch_step("installed")), checksum:  Digest::SHA256.hexdigest(""),
                                                              hard_exit: true))
      .to match(failure_with("Cask sandbox payload checksum mismatch."))
  end

  it "rejects unknown actions" do
    expect(run_worker({ "action" => "install" }, hard_exit: true))
      .to match([[a_hash_including("json_class" => "ArgumentError", "m" => "unknown sandboxed cask action: install")],
                 1])
  end
end
