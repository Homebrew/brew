# typed: true
# frozen_string_literal: true

require "sandbox"
require "securerandom"

RSpec.describe Sandbox, :needs_macos do
  sig { returns(Sandbox) }
  subject(:sandbox) { described_class.new }

  sig { returns(Pathname) }
  let(:dir) { mktmpdir }

  def file = dir/"foo"

  sig { params(repository: Pathname).void }
  def configure_install_hook(repository)
    target = write_test_file(repository/"bin/brew", "#!/bin/sh\n")
    (dir/"bin/brew").make_relative_symlink target if repository != dir
    stub_const("HOMEBREW_PREFIX", dir)
    stub_const("HOMEBREW_REPOSITORY", repository)
    stub_const("HOMEBREW_LIBRARY", repository/"Library")
    stub_const("HOMEBREW_BREW_FILE", dir/"bin/brew")
    sandbox.add_install_hook_rules(network_access_allowed: false)
    sandbox.allow_write_path dir/"bin"
    sandbox.protect_homebrew_state
  end

  # Linux may not have a group with this name.
  sig { params(name: String).void }
  def join_group(name)
    gid = 123_456
    allow(Etc).to receive(:getgrnam).and_call_original
    allow(Etc).to receive(:getgrnam).with(name).and_return(instance_double(Etc::Group, gid:))
    allow(Process).to receive(:groups).and_return([gid])
  end

  define_negated_matcher :not_matching, :matching

  before do
    unless RSpec.current_example&.metadata&.key?(:no_sandbox_run)
      skip "Sandbox not implemented." unless described_class.available?
      skip "Nested sandboxing is not supported." if described_class.nested_sandbox?
    end
  end

  describe "#seatbelt_profile", :no_sandbox_run do
    # The profile that `sandbox-exec` gets when running a command.
    def seatbelt_profile
      sandbox_profile = T.let("", String)
      allow(described_class).to receive(:ruby_command) do |_file, _sandbox_exec, _flag, profile, *_command|
        sandbox_profile = profile
        ["/usr/bin/true"]
      end
      sandbox.capture("/usr/bin/true")
      sandbox_profile
    end

    it "keeps the per-user system temporary directories writable without the download cache" do
      sandbox.allow_write_system_temp
      expect(sandbox.profile
        .rules
        .select { |rule| rule.allow && rule.operation == "file-write*" }
        .map { |rule| [rule.filter&.path, rule.filter&.type] }).to contain_exactly(
          ["/private/tmp", :subpath],
          ["/private/var/tmp", :subpath],
          ["^/private/var/folders/[^/]+/[^/]+/[C,T]/", :regex],
          [HOMEBREW_TEMP.to_s, :subpath],
        )
    end

    it "applies the brew file rules after granting install hooks access to bin" do
      configure_install_hook(dir/"Homebrew")

      rules = seatbelt_profile.partition("(allow file-write-mode (subpath \"#{dir}/bin\"))").last
      expect(rules).to include(
        "(deny file-write-unlink (literal \"#{dir}/bin\"))",
        "(deny file-write* (literal \"#{dir}/bin/brew\"))",
        "(deny file-write* (literal \"#{dir}/Homebrew/bin/brew\"))",
        "(deny file-write-mode (literal \"#{dir}/Homebrew/bin/brew\"))",
        "(deny file-write-setugid (literal \"#{dir}/Homebrew/bin/brew\"))",
      )
    end

    it "restricts macOS services even when network access is allowed" do
      expect(seatbelt_profile).to include(
        "(deny mach-lookup)", "(deny lsopen)", "(deny appleevent-send)",
        "(deny network-outbound (to unix-socket))",
        '(allow network-outbound (to unix-socket (path-literal "/private/var/run/mDNSResponder")))',
        '(global-name "com.apple.TrustEvaluationAgent")', '(global-name "com.apple.trustd")'
      )
    end

    it "does not allow Keychain or system trust evaluation when network access is denied" do
      sandbox.deny_all_network

      expect(seatbelt_profile).not_to include("com.apple.TrustEvaluationAgent",
                                              '(global-name "com.apple.trustd")')
    end

    it "does not allow network services for an offline socket exception" do
      sandbox.deny_all_network
      sandbox.allow_network path: dir, type: :subpath
      expect(seatbelt_profile).not_to include(
        "mDNSResponder", "com.apple.TrustEvaluationAgent", '(global-name "com.apple.trustd")'
      )
    end

    it "keeps offline socket access separate from system temporary writes" do
      sandbox.allow_write_system_temp
      sandbox.deny_all_network
      sandbox.allow_network path: dir, type: :subpath

      expect(seatbelt_profile.lines.grep(/\A\((?:allow|deny) network/).map(&:chomp)).to match([
        "(deny network-outbound (to unix-socket))",
        "(deny network*)",
        "(allow network* network-outbound (subpath \"#{dir}\"))",
        a_string_matching(%r{\A\(allow network\* network-outbound \(subpath ".*/homebrew-sandbox[^"]*"\)\)\z}),
      ])
    end

    it "explicitly allows outbound access to a permitted socket" do
      sandbox.deny_all_network
      sandbox.allow_network path: file

      expect(seatbelt_profile).to include("(allow network* network-outbound (literal \"#{file}\"))")
    end

    it "explicitly allows outbound access within a permitted socket directory" do
      sandbox.deny_all_network
      sandbox.allow_network path: dir, type: :subpath

      expect(seatbelt_profile).to include("(allow network* network-outbound (subpath \"#{dir}\"))")
    end

    it "allows installed Metal Toolchain discovery when network access is denied" do
      sandbox.deny_all_network

      expect(seatbelt_profile).to include('(global-name "com.apple.mobileassetd.v2")')
    end

    it "allows runtime Metal compilation when network access is denied" do
      sandbox.deny_all_network

      expect(seatbelt_profile).to include('(xpc-service-name "com.apple.MTLCompilerService")')
    end

    it "allows process discovery when network access is denied" do
      sandbox.deny_all_network

      expect(seatbelt_profile).to include('(global-name "com.apple.sysmond")')
    end

    it "allows icon type lookup when network access is denied" do
      sandbox.deny_all_network

      expect(seatbelt_profile).to include('(global-name "com.apple.lsd.mapdb")')
    end
  end

  describe "#capture", :no_sandbox_run do
    it "disclaims responsibility before applying the sandbox profile" do
      expect(described_class).to receive(:ruby_command)
        .with("utils/disclaim.rb", "/usr/bin/sandbox-exec", "-p", /\A\(version 1\)/, "/bin/echo", "hello world")
        .and_return(["/usr/bin/true"])

      sandbox.capture("/bin/echo", args: ["hello world"])
    end
  end

  describe "TCC responsibility" do
    let(:check_responsibility) do
      <<~RUBY
        puts Fiddle::Function.new(
          Fiddle::Handle::DEFAULT["responsibility_get_pid_responsible_for_pid"],
          [Fiddle::TYPE_INT], Fiddle::TYPE_INT
        ).call(Process.pid) == Process.pid
      RUBY
    end

    it "disclaims responsibility for interactive workers or warns" do
      expect do
        sandbox.run RbConfig.ruby, "-r", HOMEBREW_LIBRARY_PATH/"standalone", "-rfiddle", "-e", check_responsibility
      end.to output(/^true\r?$|^Warning: macOS privacy permission isolation is unavailable\./).to_stdout
    end

    it "disclaims responsibility for captured workers or warns" do
      result = sandbox.capture(RbConfig.ruby,
                               args:         ["-r", HOMEBREW_LIBRARY_PATH/"standalone", "-rfiddle", "-e",
                                              check_responsibility],
                               print_stderr: false)
      expect(result.stdout + result.stderr)
        .to match(/^true$|^Warning: macOS privacy permission isolation is unavailable\./)
    end

    context "when disclaiming falls back" do
      # Simulate inherited responsibility even when the test runner is self-responsible.
      let(:check_responsibility) { "puts false" }

      before do
        disclaim_path = (HOMEBREW_LIBRARY_PATH/"utils/disclaim").to_s.inspect
        (dir/"disclaim_fallback.rb").write <<~RUBY
          require #{disclaim_path}
          # Simulate a macOS version without the disclaim function.
          Fiddle::Function.define_singleton_method(:new) { |*| raise Fiddle::DLError }
          Utils::Disclaim.exec(ARGV)
        RUBY
        allow(described_class).to receive(:ruby_command).and_wrap_original do |original, _file, *args|
          original.call((dir/"disclaim_fallback.rb").to_s, *args)
        end
      end

      it "continues interactive workers with a warning" do
        expect do
          sandbox.run RbConfig.ruby, "-e", check_responsibility
        end.to output(a_string_including("Warning: macOS privacy permission isolation is unavailable.",
                                         "false")).to_stdout
      end

      it "continues captured workers with a warning" do
        result = sandbox.capture(RbConfig.ruby, args: ["-e", check_responsibility], print_stderr: false)
        expect([result.stdout, result.stderr])
          .to match(["false\n", /Warning: macOS privacy permission isolation is unavailable\./])
      end
    end
  end

  describe ".privileged_group", :no_sandbox_run do
    it "identifies the group that prevents relying on an outer sandbox" do
      join_group("admin")
      expect(described_class.privileged_group).to eq("admin")
    end
  end

  describe "#record_log", :no_sandbox_run do
    it "writes the denials logged while the sandbox ran to the given file" do
      denial = "kernel[0]: Sandbox: deny(1) file-write-create /foo\n"
      allow(Utils).to receive(:safe_fork)
      allow(Utils).to receive(:popen_read).and_call_original
      allow(Utils).to receive(:popen_read).with("syslog", any_args).and_return(denial)
      sandbox.record_log(file)

      sandbox.run("true", passthrough_stdin: false)

      expect(file.read).to start_with(denial)
    end
  end

  describe "#run without `sandbox-exec`", :no_sandbox_run do
    before do
      allow(described_class).to receive(:ruby_command) do |_file, _sandbox_exec, _flag, _profile, *command|
        command
      end

      # A simulated macOS still runs on the kernel of the real operating system.
      terminal_ioctl_request = if OS.kernel_name == "Linux"
        0x540E
      else
        0x20007461
      end
      allow(described_class).to receive_messages(terminal_ioctl_request:)
    end

    it "complains on failure", :fork_coverage do
      ENV["HOMEBREW_VERBOSE"] = "1"

      allow(Utils).to receive(:popen_read).and_call_original
      allow(Utils).to receive(:popen_read).with("syslog", any_args).and_return("foo")

      expect { sandbox.run "false" }
        .to raise_error(ErrorDuringExecution).and output(/foo/).to_stdout
    end
  end

  describe ".inherited_sandbox?", :no_sandbox_run do
    it "trusts the inherited descriptor when writing to a writable `brew` is denied" do
      brew_file = dir/"brew"
      FileUtils.touch brew_file
      stub_const("HOMEBREW_BREW_FILE", brew_file)
      allow(IO).to receive(:new).with(Sandbox::INHERITANCE_FD, autoclose: false).and_return($stdin)
      allow(File).to receive(:identical?).with($stdin, (HOMEBREW_LIBRARY_PATH/"sandbox.rb").to_s).and_return(true)
      allow(File).to receive(:open).and_call_original
      allow(File).to receive(:open).with(brew_file, File::WRONLY).and_raise(Errno::EROFS)

      expect(described_class.inherited_sandbox?).to be(true)
    end
  end

  describe ".avoid_nested_sandboxing?", :no_sandbox_run do
    before do
      allow(Homebrew::EnvConfig).to receive(:avoid_nested_sandboxing?).and_return(true)
      allow(described_class).to receive(:nested_sandbox?).and_return(true)
      allow(Homebrew).to receive(:default_prefix?).and_return(false)
      allow(Process).to receive(:groups).and_return([])
    end

    it "skips the sandbox for an unprivileged user in a custom prefix" do
      expect(described_class.avoid_nested_sandboxing?).to be(true)
    end

    it "is false when not opted in via the environment" do
      allow(Homebrew::EnvConfig).to receive(:avoid_nested_sandboxing?).and_return(false)
      expect(described_class.avoid_nested_sandboxing?).to be(false)
    end

    it "is false when not running inside another sandbox" do
      allow(described_class).to receive(:nested_sandbox?).and_return(false)
      expect(described_class.avoid_nested_sandboxing?).to be(false)
    end

    it "errors out in the default prefix" do
      allow(Homebrew).to receive(:default_prefix?).and_return(true)
      expect { described_class.avoid_nested_sandboxing? }.to raise_error(SystemExit)
    end

    it "errors out for a user in a privileged group" do
      join_group("admin")
      expect { described_class.avoid_nested_sandboxing? }.to raise_error(SystemExit)
    end

    it "skips the sandbox for a user in the `staff` group that every macOS user is in" do
      join_group("staff")
      expect(described_class.avoid_nested_sandboxing?).to be(true)
    end
  end

  specify "#allow_write" do
    sandbox.allow_write path: file
    sandbox.run "touch", file

    expect(file).to exist
  end

  context "with seatbelt string delimiters in the path" do
    let(:target) do
      delimiter_dir = dir/"I:\\ and \"quote\""
      delimiter_dir.mkpath
      delimiter_dir/"foo"
    end

    it "writes to a path containing the seatbelt string delimiters \\ and \"" do
      sandbox.allow_write path: target
      sandbox.run "touch", target

      expect(target).to exist
    end
  end

  describe "#run" do
    def gpgme_test_home = Pathname("gpgme-20260911-52880-n7d0ah/gpgme-2.2.0/tests/gpg")

    let(:handlers_for_scheme) do
      lambda do |scheme|
        SystemCommand.run!("/usr/bin/osascript", args: ["-l", "JavaScript", "-e", <<~JS, scheme]).stdout
          ObjC.import('CoreServices');
          function run(argv) {
            return JSON.stringify(ObjC.deepUnwrap(ObjC.castRefToObject($.LSCopyAllHandlersForURLScheme($(argv[0])))) || []);
          }
        JS
      end
    end

    def connect_to_socket(path)
      sandbox.run RbConfig.ruby, "-rsocket", "-e", "UNIXSocket.open(ARGV.fetch(0), &:close)", path
    end

    def expect_socket_link_denied
      (dir/"sockets").mkpath
      UNIXServer.open(file) do
        link = dir/"sockets/test.sock"
        yield link
        UNIXSocket.open(link.to_s, &:close)
        sandbox.allow_network path: dir/"sockets", type: :subpath
        expect { connect_to_socket(link) }.to raise_error(ErrorDuringExecution)
      end
    end

    it "denies connections to Unix sockets in writable directories" do
      UNIXServer.open(file) do
        UNIXSocket.open(file, &:close)
        sandbox.allow_write_path(dir)
        expect { connect_to_socket(file) }.to raise_error(ErrorDuringExecution)
      end
    end

    context "with Unix sockets in writable directories" do
      let(:server) { Socket.new(Socket::AF_UNIX, Socket::SOCK_DGRAM) }

      before do
        server.bind(Socket.sockaddr_un(file.to_s))
        sandbox.allow_write_path(dir)
      end

      after { server&.close }

      it "denies datagrams to the sockets" do
        expect do
          sandbox.run RbConfig.ruby, "-rsocket", "-e", <<~RUBY, file
            Socket.open(:UNIX, :DGRAM) { |socket| socket.send("test", 0, Socket.sockaddr_un(ARGV.fetch(0))) }
          RUBY
        end.to raise_error(ErrorDuringExecution)
      end
    end

    it "allows explicitly permitted Unix sockets when network access is denied" do
      UNIXServer.open(file) do
        sandbox.deny_all_network
        sandbox.allow_network path: file
        expect { connect_to_socket(file) }.not_to raise_error
      end
    end

    it "allows the child error socket when network access is denied" do
      sandbox.deny_all_network

      expect do
        sandbox.run RbConfig.ruby, "-rsocket", "-e", <<~RUBY
          UNIXSocket.open(ENV.fetch("HOMEBREW_ERROR_PIPE")) { |socket| socket.recv_io.close }
        RUBY
      end.not_to raise_error
    end

    context "with a permitted directory and no network access" do
      before do
        (dir/"sockets").mkpath
        sandbox.deny_all_network
        sandbox.allow_network path: dir, type: :subpath
      end

      it "allows Unix sockets in the directory" do
        socket = dir/"sockets/test.sock"
        UNIXServer.open(socket.to_s) do
          expect { connect_to_socket(socket) }.not_to raise_error
        end
      end
    end

    test_each([true, false]) do |network_access_allowed|
      it "runs a private Unix socket task host with network access #{network_access_allowed}" do
        sandbox.deny_all_network unless network_access_allowed
        expect do
          sandbox.run RbConfig.ruby, "-rsocket", "-rtimeout", "-e", <<~'RUBY'
            Dir.chdir(ENV.fetch("TMPDIR"))
            Dir.mkdir("sockets")
            UNIXServer.open("sockets/CoreFxPipe_task") do |server|
              pid = fork do
                Timeout.timeout(5) do
                  client = server.accept
                  client.write(client.gets.upcase)
                  client.close
                end
              end
              begin
                Timeout.timeout(5) do
                  UNIXSocket.open("sockets/CoreFxPipe_task") do |client|
                    client.sendmsg("query\n")
                    abort "Unexpected service response" unless client.gets == "QUERY\n"
                  end
                end
              ensure
                Process.wait(pid)
              end
              abort "Service failed" unless $?.success?
            end
            File.unlink("sockets/CoreFxPipe_task")
            Dir.rmdir("sockets")
          RUBY
        end.not_to raise_error
      end
    end

    context "with a private GnuPG agent" do
      let(:gpgconf) { which("gpgconf", ENV.fetch("HOMEBREW_PATH")) }

      let(:gpg_connect_agent) { which("gpg-connect-agent", ENV.fetch("HOMEBREW_PATH")) }

      before do
        skip "GnuPG not installed." if !gpgconf || !gpg_connect_agent
        # libassuan limits absolute Unix socket paths to 102 bytes on macOS.
        stub_const("HOMEBREW_TEMP", Pathname("/private/tmp"))
        sandbox.deny_all_network
      end

      it "connects to a private GnuPG agent at the gpgme build path when network access is denied" do
        expect do
          sandbox.run RbConfig.ruby, "-rfileutils", "-e", <<~RUBY, gpgconf, gpg_connect_agent, gpgme_test_home
            home = File.join(ENV.fetch("TMPDIR"), ARGV.fetch(2))
            FileUtils.mkdir_p(home, mode: 0700)
            ENV["GNUPGHOME"] = home
            begin
              abort "Agent connection failed" unless system(ARGV.fetch(1), "GETINFO pid", "/bye")
            ensure
              system(ARGV.fetch(0), "--kill", "all")
            end
          RUBY
        end.not_to raise_error
      end
    end

    it "keeps gpgme's private Unix socket paths within libassuan's macOS limit" do
      stub_const("HOMEBREW_TEMP", Pathname("/private/tmp"))
      sandbox.deny_all_network

      expect do
        sandbox.run RbConfig.ruby, "-rfileutils", "-rsocket", "-e", <<~'RUBY', gpgme_test_home
          socket = File.join(ENV.fetch("TMPDIR"), ARGV.fetch(0), "S.gpg-agent.browser")
          abort "Socket path exceeds libassuan's macOS limit: #{socket.bytesize} bytes" if socket.bytesize > 102
          FileUtils.mkdir_p(File.dirname(socket), mode: 0700)
          UNIXServer.open(socket, &:close)
        RUBY
      end.not_to raise_error
    end

    context "when network access is denied" do
      before do
        sandbox.allow_write_path(dir)
        sandbox.deny_all_network
        sandbox.allow_network path: dir, type: :subpath
      end

      it "allows a private datagram service" do
        expect do
          sandbox.run RbConfig.ruby, "-rsocket", "-rtimeout", "-e", <<~RUBY, file
            Socket.open(:UNIX, :DGRAM) do |server|
              server.bind(Socket.sockaddr_un(ARGV.fetch(0)))
              Socket.open(:UNIX, :DGRAM) do |client|
                client.connect(Socket.sockaddr_un(ARGV.fetch(0)))
                client.send("message", 0)
                Timeout.timeout(5) { abort "Unexpected datagram" unless server.recv(64) == "message" }
              end
            end
            File.unlink(ARGV.fetch(0))
          RUBY
        end.not_to raise_error
      end

      it "allows HTTP over a private Unix socket" do
        expect do
          sandbox.run RbConfig.ruby, "-rsocket", "-rtimeout", "-e", <<~'RUBY', file
            UNIXServer.open(ARGV.fetch(0)) do |server|
              pid = fork do
                Timeout.timeout(10) do
                  client = server.accept
                  loop { break if client.gets == "\r\n" }
                  client.write("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nOK")
                  client.close
                end
              end
              begin
                response = IO.popen(["/usr/bin/curl", "--fail", "--silent", "--show-error", "--max-time", "5",
                                     "--noproxy", "*", "--unix-socket", ARGV.fetch(0), "http://localhost/"], &:read)
                abort "Unexpected HTTP response" unless $?.success? && response == "OK"
              ensure
                Process.wait(pid)
              end
              abort "HTTP service failed" unless $?.success?
            end
            File.unlink(ARGV.fetch(0))
          RUBY
        end.not_to raise_error
      end
    end

    context "with Unix sockets outside a permitted directory" do
      before { (dir/"sockets").mkpath }

      it "denies socket access" do
        UNIXServer.open(file) do
          sandbox.allow_network path: dir/"sockets", type: :subpath

          expect { sandbox.run RbConfig.ruby, "-rsocket", "-e", "UNIXSocket.open(ARGV.fetch(0), &:close)", file }
            .to raise_error(ErrorDuringExecution)
        end
      end
    end

    it "denies symlinks to Unix sockets outside a permitted directory" do
      expect_socket_link_denied { |link| link.make_symlink(file) }
    end

    it "denies hard links to Unix sockets outside a permitted directory" do
      expect_socket_link_denied { |link| File.link(file, link) }
    end

    context "when network access is allowed" do
      let(:server) { TCPServer.new("127.0.0.1", 0) }

      it "allows TCP connections" do
        expect do
          sandbox.run RbConfig.ruby, "-rsocket", "-e", <<~RUBY, server.addr[1].to_s
            TCPSocket.open("127.0.0.1", ARGV.fetch(0).to_i, &:close)
          RUBY
        end.not_to raise_error
      ensure
        server&.close
      end
    end

    it "allows DNS resolution when network access is allowed", :needs_network do
      expect do
        sandbox.run RbConfig.ruby, "-rsocket", "-e", 'Socket.getaddrinfo("formulae.brew.sh", 443)'
      end.not_to raise_error
    end

    it "allows HTTPS downloads in network-enabled install hooks", :needs_network do
      sandbox.add_install_hook_rules(network_access_allowed: true)

      expect do
        sandbox.run "/usr/bin/curl", "--fail", "--silent", "--show-error", "--max-time", "15",
                    "--output", file, "https://formulae.brew.sh/api/formula/hello.json"
      end.not_to raise_error
    end

    it "keeps bin/brew read-only while allowing install hooks to write other files in bin", :aggregate_failures do
      configure_install_hook(dir)

      expect { sandbox.run "touch", dir/"bin/other" }.not_to raise_error
      expect { sandbox.run "/bin/sh", "-c", ': > "$1"', "--", dir/"bin/brew" }.to raise_error(ErrorDuringExecution)
      expect { sandbox.run "chmod", "700", dir/"bin/brew" }.to raise_error(ErrorDuringExecution)
      expect { sandbox.run "mv", dir/"bin", dir/"old-bin" }.to raise_error(ErrorDuringExecution)
    end

    it "keeps the bin/brew symlink and its target read-only for install hooks", :aggregate_failures do
      configure_install_hook(dir/"Homebrew")

      expect { sandbox.run "/bin/sh", "-c", ': > "$1"', "--", dir/"bin/brew" }.to raise_error(ErrorDuringExecution)
      expect { sandbox.run "rm", "-f", dir/"bin/brew" }.to raise_error(ErrorDuringExecution)
    end

    it "allows extended attribute changes in offline install hooks" do
      file.write("test")
      sandbox.add_install_hook_rules(network_access_allowed: false)

      expect do
        sandbox.run "/bin/sh", "-ec", <<~SH, "--", file
          /usr/bin/xattr -wx com.apple.FinderInfo 5445535400000000000000000000000000000000000000000000000000000000 "$1"
          /usr/bin/xattr -d com.apple.FinderInfo "$1"
        SH
      end.not_to raise_error
    end

    context "with the Metal compiler installed" do
      before do
        unless SystemCommand.run("/usr/bin/xcrun",
                                 args: ["--no-cache", "--sdk", "macosx", "metal", "--version"]).success?
          skip "Metal Toolchain not installed."
        end

        sandbox.allow_write_temp_and_cache
        sandbox.allow_write_xcode
        sandbox.deny_read_home
        sandbox.deny_all_network
      end

      it "discovers the installed Metal compiler without using the xcrun cache" do
        expect { sandbox.run "/usr/bin/xcrun", "--no-cache", "--sdk", "macosx", "metal", "--version" }
          .not_to raise_error
      end
    end

    context "with a Metal device" do
      before do
        SystemCommand.run!("/usr/bin/clang", args: [
          "-fobjc-arc", "-framework", "Foundation", "-framework", "Metal", fixture("metal.m"), "-o", file
        ])
        control = SystemCommand.run(file)
        skip "Metal device not available." if control.exit_status == 77

        control.assert_success!
        sandbox.allow_write_temp_and_cache
        sandbox.deny_read_home
        sandbox.deny_all_network
      end

      it "compiles a fresh Metal kernel when network access is denied" do
        expect { sandbox.run file }.not_to raise_error
      end
    end

    it "allows pgrep to find a child process when network access is denied" do
      sandbox.deny_all_network

      expect do
        sandbox.run RbConfig.ruby, "-e", <<~RUBY
          pid = spawn "/bin/sleep", "10"
          begin
            output = IO.popen(["/usr/bin/pgrep", "-P", Process.pid.to_s], &:read)
            abort "Child process not found" unless $?.success? && output.lines.map(&:to_i).include?(pid)
          ensure
            Process.kill("TERM", pid)
            Process.wait(pid)
          end
        RUBY
      end.not_to raise_error
    end

    it "converts an iconset when network access is denied" do
      SystemCommand.run!("/usr/bin/iconutil", args: [
        "-c", "iconset",
        "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/GenericApplicationIcon.icns",
        "-o", dir/"Test.iconset"
      ])
      sandbox.allow_write_temp_and_cache
      sandbox.deny_all_network
      sandbox.run "/usr/bin/iconutil", "-c", "icns", dir/"Test.iconset", "-o", dir/"Test.icns"

      expect(dir/"Test.icns").to exist
    end

    it "reports an empty array for an unregistered URL scheme" do
      expect(handlers_for_scheme.call("org.homebrew.sandbox-#{SecureRandom.uuid}")).to eq("[]\n")
    end

    it "reports registered HTTP URL handlers" do
      expect(JSON.parse(handlers_for_scheme.call("http"))).not_to be_empty
    end

    it "prevents LaunchServices from launching an application outside the sandbox" do
      app = dir/"SandboxTest.app"
      SystemCommand.run!("/usr/bin/osacompile", args: ["-o", app, "-e", "return"])
      SystemCommand.run!("/usr/bin/open", args: ["-W", "-n", app])
      sandbox.allow_write_temp_and_cache

      expect { sandbox.run "/usr/bin/open", "-W", "-n", app }.to raise_error(ErrorDuringExecution)
    end

    context "with a Launch Services registration tool", :needs_mac_tools do
      let(:lsregister) do
        "/System/Library/Frameworks/CoreServices.framework/Frameworks/" \
          "LaunchServices.framework/Support/lsregister"
      end

      let(:identifier) { "org.homebrew.sandbox-#{SecureRandom.uuid}" }

      let(:cache) do
        # LaunchServices does not register applications under /private/tmp.
        Dir.mktmpdir("homebrew-sandbox", "#{Dir.home(ENV.fetch("USER"))}/Library/Caches")
      end

      def app = Pathname(cache)/"SandboxTest.app"

      before do
        SystemCommand.run!("/usr/bin/osacompile", args: ["-o", app, "-e", "return"])
        SystemCommand.run!("/usr/bin/plutil", args: [
          "-replace", "CFBundleIdentifier", "-string", identifier, app/"Contents/Info.plist"
        ])
        SystemCommand.run!("/usr/bin/plutil", args: [
          "-insert", "CFBundleURLTypes", "-json", [{ CFBundleURLSchemes: [identifier] }].to_json,
          app/"Contents/Info.plist"
        ])
        sandbox.allow_write_temp_and_cache
        sandbox.allow_write_path(cache)
      end

      after do
        SystemCommand.run(lsregister, args: ["-u", app]) if app
        FileUtils.rm_r(cache)
      end

      it "prevents LaunchServices from registering a URL handler", :aggregate_failures do
        # lsregister's exit status does not indicate whether registration succeeded.
        sandbox.run "/bin/sh", "-c", '"$@"; exit 0', "--", lsregister, "-f", app
        expect(handlers_for_scheme.call(identifier)).to eq("[]\n")

        SystemCommand.run!(lsregister, args: ["-f", app])
        expect(handlers_for_scheme.call(identifier)).to include(identifier)
      end
    end

    it "fails when writing to file not specified with ##allow_write", :aggregate_failures, :fork_coverage do
      expect do
        sandbox.run "touch", file
      end.to raise_error(ErrorDuringExecution)

      expect(file).not_to exist
    end

    it "does not raise getcwd EPERM when the parent CWD is sandbox-denied" do
      denied = mktmpdir
      sandbox.deny_read_path(denied)
      Dir.chdir(denied) do
        expect { sandbox.run "/bin/pwd" }.not_to raise_error
      end
    end

    it "ignores bogus Python error" do
      ENV["HOMEBREW_VERBOSE"] = "1"

      with_bogus_error = <<~EOS
        foo
        Mar 17 02:55:06 sandboxd[342]: Python(49765) deny file-write-unlink /System/Library/Frameworks/Python.framework/Versions/2.7/lib/python2.7/distutils/errors.pyc
        bar
      EOS
      allow(Utils).to receive(:popen_read).and_call_original
      allow(Utils).to receive(:popen_read).with("syslog", any_args).and_return(with_bogus_error)

      expect { sandbox.run "false" }
        .to raise_error(ErrorDuringExecution)
        .and output(a_string_matching(/foo/).and(matching(/bar/).and(not_matching(/Python/)))).to_stdout
    end
  end

  describe "#disallow chmod on some directory" do
    it "formula does a chmod to opt" do
      expect { sandbox.run "chmod", "ug-w", HOMEBREW_PREFIX }.to raise_error(ErrorDuringExecution)
    end

    it "allows chmod on a path allowed to write" do
      mktmpdir do |path|
        FileUtils.touch path/"foo"
        sandbox.allow_write_path(path)
        expect { sandbox.run "chmod", "ug-w", path/"foo" }.not_to raise_error
      end
    end
  end

  describe "#disallow chmod SUID or SGID on some directory" do
    it "formula does a chmod 4000 to opt" do
      expect { sandbox.run "chmod", "4000", HOMEBREW_PREFIX }.to raise_error(ErrorDuringExecution)
    end

    it "allows chmod 4000 on a path allowed to write" do
      mktmpdir do |path|
        FileUtils.touch path/"foo"
        sandbox.allow_write_path(path)
        expect { sandbox.run "chmod", "4000", path/"foo" }.not_to raise_error
      end
    end
  end

  describe "#allow_write_xcode" do
    let(:home) { mktmpdir }

    before do
      allow(Dir).to receive(:home).with(ENV.fetch("USER")).and_return(home)
    end

    it "only adds rules for the directories used by Xcode", :no_sandbox_run do
      sandbox.allow_write_xcode

      allow_rules = sandbox.profile.rules.select { |rule| rule.operation == "file-write*" }
      allow_paths = allow_rules.map { |rule| rule.filter&.path }
      expect(allow_paths).to eq [
        "#{home}/Library/Developer",
        "#{home}/Library/Caches/org.swift.swiftpm",
        "^/private/var/folders/[^/]+/[^/]+/T/xcrun_db(-[^/]+)?$",
      ]
    end

    it "allows writing to directories used by Xcode", :aggregate_failures do
      developer = (home/"Library/Developer").mkpath
      swiftpm = (home/"Library/Caches/org.swift.swiftpm").mkpath

      sandbox.allow_write_xcode

      # Skipping xcrun_db regex as we cannot mock the path
      expect { sandbox.run "touch", developer/"foo" }.not_to raise_error
      expect { sandbox.run "touch", swiftpm/"foo" }.not_to raise_error
      expect { sandbox.run "touch", home/"foo" }.to raise_error(ErrorDuringExecution)
    end
  end
end
