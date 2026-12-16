# typed: true
# frozen_string_literal: true

require "formula"
require "service"

RSpec.describe Homebrew::Service do
  let(:name) { "formula_name" }

  sig { params(block: T.proc.bind(Homebrew::Service).void).returns(Formula) }
  def service_formula(&block)
    formula(name, url: "https://brew.sh/test-1.0.tbz") do
      T.bind(self, T.class_of(Formula))
      service(&block)
    end
  end

  def stub_formula_with_service_sockets(sockets_var)
    service_formula do
      run opt_bin/"beanstalkd"
      sockets sockets_var
    end
  end

  describe "#std_service_path_env" do
    let(:path) do
      f = service_formula do
        run opt_bin/"beanstalkd"
        run_type :immediate
        environment_variables PATH: std_service_path_env
        error_log_path var/"log/beanstalkd.error.log"
        log_path var/"log/beanstalkd.log"
        working_dir var
        keep_alive true
      end

      f.service.std_service_path_env
    end

    it "returns valid std_service_path_env" do
      expect(path).to eq("#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin")
    end
  end

  describe "#formula_opt_bin" do
    it "is available in service blocks" do
      f = service_formula do
        run formula_opt_bin("foo")/"foo"
      end

      expect(f.service.run).to eq([(HOMEBREW_PREFIX/"opt/foo/bin/foo").to_s])
    end
  end

  describe "#process_type" do
    let(:f) do
      service_formula do
        run opt_bin/"beanstalkd"
        process_type :cow
      end
    end

    it "throws for unexpected type" do
      expect { f.service.manual_command }
        .to raise_error TypeError, "Service#process_type allows: 'background'/'standard'/'interactive'/'adaptive'"
    end
  end

  describe "#throttle_interval" do
    it "accepts a valid throttle_interval value" do
      f = service_formula do
        run opt_bin/"beanstalkd"
        throttle_interval 5
      end

      expect(f.service.throttle_interval).to be(5)
    end

    context "with a throttle_interval" do
      let(:plist) do
        f = service_formula do
          run opt_bin/"beanstalkd"
          throttle_interval 15
        end

        f.service.to_plist
      end

      it "includes the interval in plist output" do
        expect(plist).to include("<key>ThrottleInterval</key>", "<integer>15</integer>")
      end
    end

    # Launchd says that it ignores ThrottleInterval values of zero but it's not actually true.
    # https://gist.github.com/dabrahams/4092951#:~:text=Set%20%3CThrottleInterval%3E%20to,than%2010%20seconds.
    context "with a zero throttle_interval" do
      let(:plist) do
        f = service_formula do
          run opt_bin/"beanstalkd"
          throttle_interval 0
        end

        f.service.to_plist
      end

      it "includes zero in plist output" do
        expect(plist).to include("<key>ThrottleInterval</key>", "<integer>0</integer>")
      end
    end

    it "does not include throttle_interval in plist when not set" do
      f = service_formula do
        run opt_bin/"beanstalkd"
      end

      plist = f.service.to_plist
      expect(plist).not_to include("<key>ThrottleInterval</key>")
    end
  end

  describe "#stop_timeout" do
    it "accepts a valid stop_timeout value" do
      f = service_formula do
        run opt_bin/"beanstalkd"
        stop_timeout 10
      end

      expect(f.service.stop_timeout).to be(10)
    end

    context "with a negative stop_timeout" do
      let(:test_service) do
        service_formula do
          run opt_bin/"beanstalkd"
          stop_timeout(-5)
        end.service
      end

      it "raises an error" do
        expect { test_service }.to raise_error TypeError, "Service#stop_timeout must be a non-negative integer"
      end
    end

    context "with an exit timeout" do
      let(:plist) do
        f = service_formula do
          run opt_bin/"beanstalkd"
          stop_timeout 15
        end

        f.service.to_plist
      end

      it "includes ExitTimeOut in plist output" do
        expect(plist).to include("<key>ExitTimeOut</key>\n\t<integer>15</integer>")
      end
    end

    it "does not include ExitTimeOut in plist when not set" do
      f = service_formula do
        run opt_bin/"beanstalkd"
      end

      plist = f.service.to_plist
      expect(plist).not_to include("<key>ExitTimeOut</key>")
    end

    context "with a stop timeout" do
      let(:unit) do
        f = service_formula do
          run opt_bin/"beanstalkd"
          stop_timeout 20
        end

        f.service.to_systemd_unit
      end

      it "includes TimeoutStopSec in systemd unit output" do
        expect(unit).to include("TimeoutStopSec=20")
      end
    end

    it "does not include TimeoutStopSec in systemd unit when not set" do
      f = service_formula do
        run opt_bin/"beanstalkd"
      end

      unit = f.service.to_systemd_unit
      expect(unit).not_to include("TimeoutStopSec=")
    end
  end

  describe "#nice" do
    it "accepts a valid nice level" do
      f = service_formula do
        run opt_bin/"beanstalkd"
        nice 5
      end

      expect(f.service.nice).to be(5)
    end

    context "with negative nice values without require_root" do
      let(:test_service) do
        service_formula do
          run opt_bin/"beanstalkd"
          nice(-10)
        end.service
      end

      it "raises an error" do
        expect do
          test_service
        end.to raise_error TypeError, "Service#nice: require_root true is required for negative nice values"
      end
    end

    context "when require_root is set" do
      let(:f) do
        service_formula do
          run opt_bin/"beanstalkd"
          require_root true
          nice(-10)
        end
      end

      it "allows negative nice values", :aggregate_failures do
        expect(f.service.requires_root?).to be(true)
        expect { f.service.to_plist }.not_to raise_error
      end
    end

    context "for positive nice values" do
      let(:f) do
        service_formula do
          run opt_bin/"beanstalkd"
          nice 10
        end
      end

      it "does not require require_root", :aggregate_failures do
        expect(f.service.requires_root?).to be(false)
        expect { f.service.to_plist }.not_to raise_error
      end
    end

    it "accepts nice value of zero" do
      f = service_formula do
        run opt_bin/"beanstalkd"
        nice 0
      end

      expect(f.service).to have_attributes(nice: be(0), requires_root?: be(false))
    end

    context "with a nice value in a plist" do
      let(:plist) do
        f = service_formula do
          run opt_bin/"beanstalkd"
          nice 5
        end

        f.service.to_plist
      end

      it "includes the configured value" do
        expect(plist).to include("<key>Nice</key>", "<integer>5</integer>")
      end
    end

    context "with a nice value in a systemd unit" do
      let(:unit) do
        f = service_formula do
          run opt_bin/"beanstalkd"
          require_root true
          nice(-5)
        end

        f.service.to_systemd_unit
      end

      it "includes the configured value" do
        expect(unit).to include("Nice=-5")
      end
    end

    it "does not include nice in plist when not set" do
      f = service_formula do
        run opt_bin/"beanstalkd"
      end

      plist = f.service.to_plist
      expect(plist).not_to include("<key>Nice</key>")
    end

    it "does not include nice in systemd unit when not set" do
      f = service_formula do
        run opt_bin/"beanstalkd"
      end

      unit = f.service.to_systemd_unit
      expect(unit).not_to include("Nice=")
    end

    context "with a nice value below the minimum" do
      let(:test_service) do
        service_formula do
          run opt_bin/"beanstalkd"
          nice(-21)
        end.service
      end

      it "raises an error" do
        expect { test_service }.to raise_error TypeError, "Service#nice value should be in -20..19"
      end
    end

    context "with a nice value above the maximum" do
      let(:test_service) do
        service_formula do
          run opt_bin/"beanstalkd"
          nice 20
        end.service
      end

      it "raises an error" do
        expect { test_service }.to raise_error TypeError, "Service#nice value should be in -20..19"
      end
    end
  end

  describe "#keep_alive" do
    let(:f) do
      service_formula do
        run opt_bin/"beanstalkd"
        keep_alive test: "key"
      end
    end

    it "throws for unexpected keys" do
      expect { f.service.manual_command }
        .to raise_error TypeError, "Service#keep_alive only allows: [:always, :successful_exit, :crashed, :path]"
    end
  end

  describe "#requires_root?" do
    it "returns status when set" do
      f = service_formula do
        run opt_bin/"beanstalkd"
        require_root true
      end

      expect(f.service.requires_root?).to be(true)
    end

    it "returns status when not set" do
      f = service_formula do
        run opt_bin/"beanstalkd"
      end

      expect(f.service.requires_root?).to be(false)
    end
  end

  describe "#run_type" do
    let(:f) do
      service_formula do
        run opt_bin/"beanstalkd"
        run_type :cow
      end
    end

    it "throws for unexpected type" do
      expect { f.service.manual_command }
        .to raise_error TypeError, "Service#run_type allows: 'immediate'/'interval'/'cron'"
    end
  end

  describe "#sockets" do
    let(:sockets_type_error_message) { "Service#sockets a formatted socket definition as <type>://<host>:<port>" }

    it "throws for missing type" do
      [
        stub_formula_with_service_sockets("127.0.0.1:80"),
        stub_formula_with_service_sockets({ socket: "127.0.0.1:80" }),
      ].each do |f|
        expect { f.service.manual_command }.to raise_error TypeError, sockets_type_error_message
      end
    end

    it "throws for missing host" do
      [
        stub_formula_with_service_sockets("tcp://:80"),
        stub_formula_with_service_sockets({ socket: "tcp://:80" }),
      ].each do |f|
        expect { f.service.manual_command }.to raise_error TypeError, sockets_type_error_message
      end
    end

    it "throws for missing port" do
      [
        stub_formula_with_service_sockets("tcp://127.0.0.1"),
        stub_formula_with_service_sockets({ socket: "tcp://127.0.0.1" }),
      ].each do |f|
        expect { f.service.manual_command }.to raise_error TypeError, sockets_type_error_message
      end
    end

    it "throws for invalid host" do
      [
        stub_formula_with_service_sockets("tcp://300.0.0.1:80"),
        stub_formula_with_service_sockets({ socket: "tcp://300.0.0.1:80" }),
      ].each do |f|
        expect do
          f.service.manual_command
        end.to raise_error TypeError, "Service#sockets expects a valid ipv4 or ipv6 host address"
      end
    end
  end

  describe "#manual_command" do
    describe "manual execution" do
      let(:path) do
        f = service_formula do
          run "#{HOMEBREW_PREFIX}/bin/beanstalkd"
          run_type :immediate
          environment_variables PATH: std_service_path_env, ETC_DIR: etc/"beanstalkd"
          error_log_path var/"log/beanstalkd.error.log"
          log_path var/"log/beanstalkd.log"
          working_dir var
          keep_alive true
        end

        f.service.manual_command
      end

      it "returns a valid manual_command" do
        expect(path).to eq("ETC_DIR=\"#{HOMEBREW_PREFIX}/etc/beanstalkd\" #{HOMEBREW_PREFIX}/bin/beanstalkd")
      end
    end

    context "without variables" do
      let(:path) do
        f = service_formula do
          run opt_bin/"beanstalkd"
          run_type :immediate
          environment_variables PATH: std_service_path_env
          error_log_path var/"log/beanstalkd.error.log"
          log_path var/"log/beanstalkd.log"
          working_dir var
          keep_alive true
        end

        f.service.manual_command
      end

      it "returns valid manual_command" do
        expect(path).to eq("#{HOMEBREW_PREFIX}/opt/formula_name/bin/beanstalkd")
      end
    end
  end

  describe "#path_dirs" do
    let(:f) do
      service_formula do
        run [opt_bin/"beanstalkd", "-l", var/"run/beanstalkd.sock", "relative/path"]
        error_log_path var/"log/beanstalkd.error.log"
        log_path var/"log/beanstalkd.log"
        input_path var/"in/beanstalkd"
        root_dir var/"root"
        working_dir var/"work"
      end
    end

    it "returns directories needed by service paths" do
      expect(f.service.path_dirs).to contain_exactly(
        HOMEBREW_PREFIX/"var/log", HOMEBREW_PREFIX/"var/in", HOMEBREW_PREFIX/"var/root", HOMEBREW_PREFIX/"var/work"
      )
    end
  end

  sig { params(block: T.proc.bind(Homebrew::Service).void).returns(Formula) }
  def beanstalkd_service(&block)
    service_formula do
      run [opt_bin/"beanstalkd", "test"]
      run_type :immediate
      error_log_path var/"log/beanstalkd.error.log"
      log_path var/"log/beanstalkd.log"
      input_path var/"in/beanstalkd"
      require_root true
      root_dir var
      working_dir var
      keep_alive true
      process_type :interactive
      restart_delay 30
      macos_legacy_timers true
      instance_exec(&block)
    end
  end

  describe "#to_plist" do
    context "with a complete service definition" do
      let(:f) do
        beanstalkd_service do
          environment_variables PATH: std_service_path_env, FOO: "BAR", ETC_DIR: etc/"beanstalkd"
          launch_only_once true
          throttle_interval 5
          stop_timeout 60
          nice 5
          interval 5
        end
      end

      it "returns a valid plist" do
        plist = f.service.to_plist
        plist_expect = <<~XML
          <?xml version="1.0" encoding="UTF-8"?>
          <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
          <plist version="1.0">
          <dict>
          \t<key>EnvironmentVariables</key>
          \t<dict>
          \t\t<key>ETC_DIR</key>
          \t\t<string>#{HOMEBREW_PREFIX}/etc/beanstalkd</string>
          \t\t<key>FOO</key>
          \t\t<string>BAR</string>
          \t\t<key>PATH</key>
          \t\t<string>#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin</string>
          \t</dict>
          \t<key>ExitTimeOut</key>
          \t<integer>60</integer>
          \t<key>KeepAlive</key>
          \t<true/>
          \t<key>Label</key>
          \t<string>sh.brew.formula_name</string>
          \t<key>LaunchOnlyOnce</key>
          \t<true/>
          \t<key>LegacyTimers</key>
          \t<true/>
          \t<key>LimitLoadToSessionType</key>
          \t<array>
          \t\t<string>Aqua</string>
          \t\t<string>Background</string>
          \t\t<string>LoginWindow</string>
          \t\t<string>StandardIO</string>
          \t\t<string>System</string>
          \t</array>
          \t<key>Nice</key>
          \t<integer>5</integer>
          \t<key>ProcessType</key>
          \t<string>Interactive</string>
          \t<key>ProgramArguments</key>
          \t<array>
          \t\t<string>#{HOMEBREW_PREFIX}/opt/formula_name/bin/beanstalkd</string>
          \t\t<string>test</string>
          \t</array>
          \t<key>RootDirectory</key>
          \t<string>#{HOMEBREW_PREFIX}/var</string>
          \t<key>RunAtLoad</key>
          \t<true/>
          \t<key>StandardErrorPath</key>
          \t<string>#{HOMEBREW_PREFIX}/var/log/beanstalkd.error.log</string>
          \t<key>StandardInPath</key>
          \t<string>#{HOMEBREW_PREFIX}/var/in/beanstalkd</string>
          \t<key>StandardOutPath</key>
          \t<string>#{HOMEBREW_PREFIX}/var/log/beanstalkd.log</string>
          \t<key>ThrottleInterval</key>
          \t<integer>5</integer>
          \t<key>TimeOut</key>
          \t<integer>30</integer>
          \t<key>WorkingDirectory</key>
          \t<string>#{HOMEBREW_PREFIX}/var</string>
          </dict>
          </plist>
        XML
        expect(plist).to eq(plist_expect)
      end
    end

    it "returns valid plist with socket" do
      plist_expect = <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        \t<key>Label</key>
        \t<string>sh.brew.formula_name</string>
        \t<key>LimitLoadToSessionType</key>
        \t<array>
        \t\t<string>Aqua</string>
        \t\t<string>Background</string>
        \t\t<string>LoginWindow</string>
        \t\t<string>StandardIO</string>
        \t\t<string>System</string>
        \t</array>
        \t<key>ProgramArguments</key>
        \t<array>
        \t\t<string>#{HOMEBREW_PREFIX}/opt/formula_name/bin/beanstalkd</string>
        \t</array>
        \t<key>RunAtLoad</key>
        \t<true/>
        \t<key>Sockets</key>
        \t<dict>
        \t\t<key>listeners</key>
        \t\t<dict>
        \t\t\t<key>SockNodeName</key>
        \t\t\t<string>127.0.0.1</string>
        \t\t\t<key>SockProtocol</key>
        \t\t\t<string>TCP</string>
        \t\t\t<key>SockServiceName</key>
        \t\t\t<string>80</string>
        \t\t</dict>
        \t</dict>
        </dict>
        </plist>
      XML

      [
        stub_formula_with_service_sockets("tcp://127.0.0.1:80"),
        stub_formula_with_service_sockets({ listeners: "tcp://127.0.0.1:80" }),
      ].each do |f|
        plist = f.service.to_plist
        expect(plist).to eq(plist_expect)
      end
    end

    context "with multiple sockets" do
      let(:f) do
        service_formula do
          run [opt_bin/"beanstalkd", "test"]
          sockets socket: "tcp://0.0.0.0:80", socket_tls: "tcp://0.0.0.0:443"
        end
      end

      it "returns valid plist" do
        plist = f.service.to_plist
        plist_expect = <<~XML
          <?xml version="1.0" encoding="UTF-8"?>
          <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
          <plist version="1.0">
          <dict>
          \t<key>Label</key>
          \t<string>sh.brew.formula_name</string>
          \t<key>LimitLoadToSessionType</key>
          \t<array>
          \t\t<string>Aqua</string>
          \t\t<string>Background</string>
          \t\t<string>LoginWindow</string>
          \t\t<string>StandardIO</string>
          \t\t<string>System</string>
          \t</array>
          \t<key>ProgramArguments</key>
          \t<array>
          \t\t<string>#{HOMEBREW_PREFIX}/opt/formula_name/bin/beanstalkd</string>
          \t\t<string>test</string>
          \t</array>
          \t<key>RunAtLoad</key>
          \t<true/>
          \t<key>Sockets</key>
          \t<dict>
          \t\t<key>socket</key>
          \t\t<dict>
          \t\t\t<key>SockNodeName</key>
          \t\t\t<string>0.0.0.0</string>
          \t\t\t<key>SockProtocol</key>
          \t\t\t<string>TCP</string>
          \t\t\t<key>SockServiceName</key>
          \t\t\t<string>80</string>
          \t\t</dict>
          \t\t<key>socket_tls</key>
          \t\t<dict>
          \t\t\t<key>SockNodeName</key>
          \t\t\t<string>0.0.0.0</string>
          \t\t\t<key>SockProtocol</key>
          \t\t\t<string>TCP</string>
          \t\t\t<key>SockServiceName</key>
          \t\t\t<string>443</string>
          \t\t</dict>
          \t</dict>
          </dict>
          </plist>
        XML
        expect(plist).to eq(plist_expect)
      end
    end

    context "with a partial service definition" do
      let(:f) do
        service_formula do
          run opt_bin/"beanstalkd"
          run_type :immediate
        end
      end

      it "returns a valid partial plist" do
        plist = f.service.to_plist
        plist_expect = <<~XML
          <?xml version="1.0" encoding="UTF-8"?>
          <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
          <plist version="1.0">
          <dict>
          \t<key>Label</key>
          \t<string>sh.brew.formula_name</string>
          \t<key>LimitLoadToSessionType</key>
          \t<array>
          \t\t<string>Aqua</string>
          \t\t<string>Background</string>
          \t\t<string>LoginWindow</string>
          \t\t<string>StandardIO</string>
          \t\t<string>System</string>
          \t</array>
          \t<key>ProgramArguments</key>
          \t<array>
          \t\t<string>#{HOMEBREW_PREFIX}/opt/formula_name/bin/beanstalkd</string>
          \t</array>
          \t<key>RunAtLoad</key>
          \t<true/>
          </dict>
          </plist>
        XML
        expect(plist).to eq(plist_expect)
      end
    end

    context "with run_at_load being false" do
      let(:f) do
        service_formula do
          run opt_bin/"beanstalkd"
          run_type :immediate
          run_at_load false
        end
      end

      it "returns valid partial plist" do
        plist = f.service.to_plist
        plist_expect = <<~XML
          <?xml version="1.0" encoding="UTF-8"?>
          <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
          <plist version="1.0">
          <dict>
          \t<key>Label</key>
          \t<string>sh.brew.formula_name</string>
          \t<key>LimitLoadToSessionType</key>
          \t<array>
          \t\t<string>Aqua</string>
          \t\t<string>Background</string>
          \t\t<string>LoginWindow</string>
          \t\t<string>StandardIO</string>
          \t\t<string>System</string>
          \t</array>
          \t<key>ProgramArguments</key>
          \t<array>
          \t\t<string>#{HOMEBREW_PREFIX}/opt/formula_name/bin/beanstalkd</string>
          \t</array>
          \t<key>RunAtLoad</key>
          \t<false/>
          </dict>
          </plist>
        XML
        expect(plist).to eq(plist_expect)
      end
    end

    context "with an interval" do
      let(:f) do
        service_formula do
          run opt_bin/"beanstalkd"
          run_type :interval
          interval 5
        end
      end

      it "returns a valid interval plist" do
        plist = f.service.to_plist
        plist_expect = <<~XML
          <?xml version="1.0" encoding="UTF-8"?>
          <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
          <plist version="1.0">
          <dict>
          \t<key>Label</key>
          \t<string>sh.brew.formula_name</string>
          \t<key>LimitLoadToSessionType</key>
          \t<array>
          \t\t<string>Aqua</string>
          \t\t<string>Background</string>
          \t\t<string>LoginWindow</string>
          \t\t<string>StandardIO</string>
          \t\t<string>System</string>
          \t</array>
          \t<key>ProgramArguments</key>
          \t<array>
          \t\t<string>#{HOMEBREW_PREFIX}/opt/formula_name/bin/beanstalkd</string>
          \t</array>
          \t<key>RunAtLoad</key>
          \t<true/>
          \t<key>StartInterval</key>
          \t<integer>5</integer>
          </dict>
          </plist>
        XML
        expect(plist).to eq(plist_expect)
      end
    end

    context "with a cron schedule" do
      let(:f) do
        service_formula do
          run opt_bin/"beanstalkd"
          run_type :cron
          cron "@daily"
        end
      end

      it "returns a valid cron plist" do
        plist = f.service.to_plist
        plist_expect = <<~XML
          <?xml version="1.0" encoding="UTF-8"?>
          <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
          <plist version="1.0">
          <dict>
          \t<key>Label</key>
          \t<string>sh.brew.formula_name</string>
          \t<key>LimitLoadToSessionType</key>
          \t<array>
          \t\t<string>Aqua</string>
          \t\t<string>Background</string>
          \t\t<string>LoginWindow</string>
          \t\t<string>StandardIO</string>
          \t\t<string>System</string>
          \t</array>
          \t<key>ProgramArguments</key>
          \t<array>
          \t\t<string>#{HOMEBREW_PREFIX}/opt/formula_name/bin/beanstalkd</string>
          \t</array>
          \t<key>RunAtLoad</key>
          \t<true/>
          \t<key>StartCalendarInterval</key>
          \t<dict>
          \t\t<key>Hour</key>
          \t\t<integer>0</integer>
          \t\t<key>Minute</key>
          \t\t<integer>0</integer>
          \t</dict>
          </dict>
          </plist>
        XML
        expect(plist).to eq(plist_expect)
      end
    end

    context "with a keepalive exit condition" do
      let(:f) do
        service_formula do
          run opt_bin/"beanstalkd"
          keep_alive successful_exit: false
        end
      end

      it "returns a valid plist" do
        plist = f.service.to_plist
        plist_expect = <<~XML
          <?xml version="1.0" encoding="UTF-8"?>
          <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
          <plist version="1.0">
          <dict>
          \t<key>KeepAlive</key>
          \t<dict>
          \t\t<key>SuccessfulExit</key>
          \t\t<false/>
          \t</dict>
          \t<key>Label</key>
          \t<string>sh.brew.formula_name</string>
          \t<key>LimitLoadToSessionType</key>
          \t<array>
          \t\t<string>Aqua</string>
          \t\t<string>Background</string>
          \t\t<string>LoginWindow</string>
          \t\t<string>StandardIO</string>
          \t\t<string>System</string>
          \t</array>
          \t<key>ProgramArguments</key>
          \t<array>
          \t\t<string>#{HOMEBREW_PREFIX}/opt/formula_name/bin/beanstalkd</string>
          \t</array>
          \t<key>RunAtLoad</key>
          \t<true/>
          </dict>
          </plist>
        XML
        expect(plist).to eq(plist_expect)
      end
    end

    context "with a keepalive crash condition" do
      let(:f) do
        service_formula do
          run opt_bin/"beanstalkd"
          keep_alive crashed: true
        end
      end

      it "returns a valid plist" do
        plist = f.service.to_plist
        plist_expect = <<~XML
          <?xml version="1.0" encoding="UTF-8"?>
          <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
          <plist version="1.0">
          <dict>
          \t<key>KeepAlive</key>
          \t<dict>
          \t\t<key>Crashed</key>
          \t\t<true/>
          \t</dict>
          \t<key>Label</key>
          \t<string>sh.brew.formula_name</string>
          \t<key>LimitLoadToSessionType</key>
          \t<array>
          \t\t<string>Aqua</string>
          \t\t<string>Background</string>
          \t\t<string>LoginWindow</string>
          \t\t<string>StandardIO</string>
          \t\t<string>System</string>
          \t</array>
          \t<key>ProgramArguments</key>
          \t<array>
          \t\t<string>#{HOMEBREW_PREFIX}/opt/formula_name/bin/beanstalkd</string>
          \t</array>
          \t<key>RunAtLoad</key>
          \t<true/>
          </dict>
          </plist>
        XML
        expect(plist).to eq(plist_expect)
      end
    end

    context "with a keepalive path condition" do
      let(:f) do
        service_formula do
          run opt_bin/"beanstalkd"
          keep_alive path: opt_pkgshare/"test-path"
        end
      end

      it "returns a valid plist" do
        plist = f.service.to_plist
        plist_expect = <<~XML
          <?xml version="1.0" encoding="UTF-8"?>
          <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
          <plist version="1.0">
          <dict>
          \t<key>KeepAlive</key>
          \t<dict>
          \t\t<key>PathState</key>
          \t\t<string>#{HOMEBREW_PREFIX}/opt/formula_name/share/formula_name/test-path</string>
          \t</dict>
          \t<key>Label</key>
          \t<string>sh.brew.formula_name</string>
          \t<key>LimitLoadToSessionType</key>
          \t<array>
          \t\t<string>Aqua</string>
          \t\t<string>Background</string>
          \t\t<string>LoginWindow</string>
          \t\t<string>StandardIO</string>
          \t\t<string>System</string>
          \t</array>
          \t<key>ProgramArguments</key>
          \t<array>
          \t\t<string>#{HOMEBREW_PREFIX}/opt/formula_name/bin/beanstalkd</string>
          \t</array>
          \t<key>RunAtLoad</key>
          \t<true/>
          </dict>
          </plist>
        XML
        expect(plist).to eq(plist_expect)
      end
    end

    describe "plist paths" do
      let(:f) do
        service_formula do
          run [opt_sbin/"sleepwatcher", "-V", "-s", "~/.sleep", "-w", "~/.wakeup"]
          working_dir "~"
        end
      end

      it "expands paths" do
        plist = f.service.to_plist
        plist_expect = <<~XML
          <?xml version="1.0" encoding="UTF-8"?>
          <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
          <plist version="1.0">
          <dict>
          \t<key>Label</key>
          \t<string>sh.brew.formula_name</string>
          \t<key>LimitLoadToSessionType</key>
          \t<array>
          \t\t<string>Aqua</string>
          \t\t<string>Background</string>
          \t\t<string>LoginWindow</string>
          \t\t<string>StandardIO</string>
          \t\t<string>System</string>
          \t</array>
          \t<key>ProgramArguments</key>
          \t<array>
          \t\t<string>#{HOMEBREW_PREFIX}/opt/formula_name/sbin/sleepwatcher</string>
          \t\t<string>-V</string>
          \t\t<string>-s</string>
          \t\t<string>#{Dir.home}/.sleep</string>
          \t\t<string>-w</string>
          \t\t<string>#{Dir.home}/.wakeup</string>
          \t</array>
          \t<key>RunAtLoad</key>
          \t<true/>
          \t<key>WorkingDirectory</key>
          \t<string>#{Dir.home}</string>
          </dict>
          </plist>
        XML
        expect(plist).to eq(plist_expect)
      end
    end
  end

  describe "#to_systemd_unit" do
    context "with a complete unit definition" do
      let!(:unit) do
        f = beanstalkd_service do
          environment_variables PATH: std_service_path_env, FOO: "BAR"
          stop_timeout 45
          nice(-15)
        end

        f.service.to_systemd_unit
      end

      it "returns a valid unit" do
        std_path = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin"
        unit_expect = <<~SYSTEMD
          [Unit]
          Description=Homebrew generated unit for formula_name

          [Install]
          WantedBy=default.target

          [Service]
          Type=simple
          ExecStart="#{HOMEBREW_PREFIX}/opt/#{name}/bin/beanstalkd" "test"
          Restart=on-failure
          RestartSec=30
          TimeoutStopSec=45
          Nice=-15
          WorkingDirectory=#{HOMEBREW_PREFIX}/var
          RootDirectory=#{HOMEBREW_PREFIX}/var
          StandardInput=file:#{HOMEBREW_PREFIX}/var/in/beanstalkd
          StandardOutput=append:#{HOMEBREW_PREFIX}/var/log/beanstalkd.log
          StandardError=append:#{HOMEBREW_PREFIX}/var/log/beanstalkd.error.log
          Environment="PATH=#{std_path}"
          Environment="FOO=BAR"
        SYSTEMD
        expect(unit).to eq(unit_expect)
      end
    end

    context "with a partial oneshot definition" do
      let(:f) do
        service_formula do
          run opt_bin/"beanstalkd"
          run_type :immediate
          launch_only_once true
        end
      end

      it "returns a valid unit" do
        unit = f.service.to_systemd_unit
        unit_expect = <<~SYSTEMD
          [Unit]
          Description=Homebrew generated unit for formula_name

          [Install]
          WantedBy=default.target

          [Service]
          Type=oneshot
          ExecStart="#{HOMEBREW_PREFIX}/opt/#{name}/bin/beanstalkd"
        SYSTEMD
        expect(unit).to eq(unit_expect)
      end
    end

    describe "unit paths" do
      let(:f) do
        service_formula do
          run opt_bin/"beanstalkd"
          working_dir "~"
        end
      end

      it "expands paths" do
        unit = f.service.to_systemd_unit
        unit_expect = <<~SYSTEMD
          [Unit]
          Description=Homebrew generated unit for formula_name

          [Install]
          WantedBy=default.target

          [Service]
          Type=simple
          ExecStart="#{HOMEBREW_PREFIX}/opt/#{name}/bin/beanstalkd"
          WorkingDirectory=#{Dir.home}
        SYSTEMD
        expect(unit).to eq(unit_expect)
      end
    end

    context "with keep_alive crashed" do
      let(:f) do
        service_formula do
          run opt_bin/"beanstalkd"
          keep_alive crashed: true
        end
      end

      it "returns valid unit" do
        unit = f.service.to_systemd_unit
        unit_expect = <<~SYSTEMD
          [Unit]
          Description=Homebrew generated unit for formula_name

          [Install]
          WantedBy=default.target

          [Service]
          Type=simple
          ExecStart="#{HOMEBREW_PREFIX}/opt/#{name}/bin/beanstalkd"
          Restart=on-failure
        SYSTEMD
        expect(unit).to eq(unit_expect)
      end
    end

    context "with keep_alive successful_exit" do
      let(:f) do
        service_formula do
          run opt_bin/"beanstalkd"
          keep_alive successful_exit: true
        end
      end

      it "returns valid unit" do
        unit = f.service.to_systemd_unit
        unit_expect = <<~SYSTEMD
          [Unit]
          Description=Homebrew generated unit for formula_name

          [Install]
          WantedBy=default.target

          [Service]
          Type=simple
          ExecStart="#{HOMEBREW_PREFIX}/opt/#{name}/bin/beanstalkd"
          Restart=on-success
        SYSTEMD
        expect(unit).to eq(unit_expect)
      end
    end

    context "with keep_alive successful_exit false" do
      let(:f) do
        service_formula do
          run opt_bin/"beanstalkd"
          keep_alive successful_exit: false
        end
      end

      it "returns valid unit" do
        unit = f.service.to_systemd_unit
        unit_expect = <<~SYSTEMD
          [Unit]
          Description=Homebrew generated unit for formula_name

          [Install]
          WantedBy=default.target

          [Service]
          Type=simple
          ExecStart="#{HOMEBREW_PREFIX}/opt/#{name}/bin/beanstalkd"
          Restart=on-failure
        SYSTEMD
        expect(unit).to eq(unit_expect)
      end
    end

    context "with stop_timeout" do
      let(:f) do
        service_formula do
          run opt_bin/"beanstalkd"
          stop_timeout 25
        end
      end

      it "returns valid unit" do
        unit = f.service.to_systemd_unit
        unit_expect = <<~SYSTEMD
          [Unit]
          Description=Homebrew generated unit for formula_name

          [Install]
          WantedBy=default.target

          [Service]
          Type=simple
          ExecStart="#{HOMEBREW_PREFIX}/opt/#{name}/bin/beanstalkd"
          TimeoutStopSec=25
        SYSTEMD
        expect(unit).to eq(unit_expect)
      end
    end

    context "when keep_alive is false" do
      let(:f) do
        service_formula do
          run opt_bin/"beanstalkd"
          keep_alive false
        end
      end

      it "returns valid unit without restart" do
        unit = f.service.to_systemd_unit
        unit_expect = <<~SYSTEMD
          [Unit]
          Description=Homebrew generated unit for formula_name

          [Install]
          WantedBy=default.target

          [Service]
          Type=simple
          ExecStart="#{HOMEBREW_PREFIX}/opt/#{name}/bin/beanstalkd"
        SYSTEMD
        expect(unit).to eq(unit_expect)
      end
    end
  end

  describe "#to_systemd_timer" do
    context "with a complete timer definition" do
      let(:f) do
        service_formula do
          run [opt_bin/"beanstalkd", "test"]
          run_type :interval
          interval 5
        end
      end

      it "returns a valid timer" do
        unit = f.service.to_systemd_timer
        unit_expect = <<~SYSTEMD
          [Unit]
          Description=Homebrew generated timer for formula_name

          [Install]
          WantedBy=timers.target

          [Timer]
          Unit=sh.brew.formula_name.service
          OnUnitActiveSec=5
        SYSTEMD
        expect(unit).to eq(unit_expect)
      end
    end

    context "with a partial timer definition" do
      let(:f) do
        service_formula do
          run opt_bin/"beanstalkd"
          run_type :immediate
        end
      end

      it "returns a valid partial timer" do
        unit = f.service.to_systemd_timer
        unit_expect = <<~SYSTEMD
          [Unit]
          Description=Homebrew generated timer for formula_name

          [Install]
          WantedBy=timers.target

          [Timer]
          Unit=sh.brew.formula_name.service

        SYSTEMD
        expect(unit).to eq(unit_expect)
      end
    end

    context "with an incomplete cron schedule" do
      let(:f) do
        service_formula do
          run opt_bin/"beanstalkd"
          run_type :cron
          cron "1 2 3 4"
        end
      end

      it "raises an error" do
        expect do
          f.service.to_systemd_timer
        end.to raise_error TypeError, "Service#parse_cron expects a valid cron syntax"
      end
    end

    test_each_hash({
      "@hourly":   "*-*-* *:00:00",
      "@daily":    "*-*-* 00:00:00",
      "@weekly":   "Sun *-*-* 00:00:00",
      "@monthly":  "*-*-1 00:00:00",
      "@yearly":   "*-1-1 00:00:00",
      "@annually": "*-1-1 00:00:00",
      "5 5 5 5 5": "Fri *-5-5 05:05:00",
    }) do |cron, calendar|
      context "with the #{cron} cron schedule" do
        let(:timer) do
          f = service_formula do
            run opt_bin/"beanstalkd"
            run_type :cron
            cron cron.to_s
          end

          f.service.to_systemd_timer
        end

        it "sets the systemd calendar" do
          unit_expect = <<~SYSTEMD
            [Unit]
            Description=Homebrew generated timer for formula_name

            [Install]
            WantedBy=timers.target

            [Timer]
            Unit=sh.brew.formula_name.service
            Persistent=true
            OnCalendar=#{calendar}
          SYSTEMD
          expect(timer).to eq(unit_expect)
        end
      end
    end
  end

  describe "#timed?" do
    it "returns false for immediate" do
      f = service_formula do
        run [opt_bin/"beanstalkd", "test"]
        run_type :immediate
      end

      expect(f.service.timed?).to be(false)
    end

    it "returns true for interval" do
      f = service_formula do
        run [opt_bin/"beanstalkd", "test"]
        run_type :interval
      end

      expect(f.service.timed?).to be(true)
    end
  end

  describe "#keep_alive?" do
    it "returns true when keep_alive set to hash" do
      f = service_formula do
        run [opt_bin/"beanstalkd", "test"]
        keep_alive crashed: true
      end

      expect(f.service.keep_alive?).to be(true)
    end

    it "returns true when keep_alive set to true" do
      f = service_formula do
        run [opt_bin/"beanstalkd", "test"]
        keep_alive true
      end

      expect(f.service.keep_alive?).to be(true)
    end

    it "returns false when keep_alive not set" do
      f = service_formula do
        run [opt_bin/"beanstalkd", "test"]
      end

      expect(f.service.keep_alive?).to be(false)
    end

    it "returns false when keep_alive set to false" do
      f = service_formula do
        run [opt_bin/"beanstalkd", "test"]
        keep_alive false
      end

      expect(f.service.keep_alive?).to be(false)
    end
  end

  describe "#command" do
    describe "run arguments" do
      let(:command) do
        f = service_formula do
          run [opt_bin/"beanstalkd", "test"]
          run_type :immediate
        end

        f.service.command
      end

      it "returns @run data" do
        expect(command).to eq(["#{HOMEBREW_PREFIX}/opt/#{name}/bin/beanstalkd", "test"])
      end
    end
  end

  describe "#command when simulating Linux" do
    around do |example|
      Homebrew::SimulateSystem.with(os: :linux) do
        example.run
      end
    end

    context "with a Linux command" do
      let(:test_formula) do
        service_formula do
          run linux: [opt_bin/"beanstalkd", "test"]
          run_type :immediate
        end
      end

      it "returns @run data" do
        command = test_formula.service.command
        expect(command).to eq(["#{HOMEBREW_PREFIX}/opt/#{name}/bin/beanstalkd", "test"])
      end
    end

    context "with a macOS-only command" do
      let(:test_formula) do
        service_formula do
          run macos: [opt_bin/"beanstalkd", "test"]
          run_type :immediate
        end
      end

      it "returns an empty result" do
        command = test_formula.service.command
        expect(command).to be_empty
      end
    end

    context "when both OS commands are defined" do
      let(:test_formula) do
        service_formula do
          run macos: [opt_bin/"beanstalkd", "test", "macos"], linux: [opt_bin/"beanstalkd", "test", "linux"]
          run_type :immediate
        end
      end

      it "returns the Linux command" do
        command = test_formula.service.command
        expect(command).to eq(["#{HOMEBREW_PREFIX}/opt/#{name}/bin/beanstalkd", "test", "linux"])
      end
    end
  end

  describe "#command when simulating macOS" do
    around do |example|
      Homebrew::SimulateSystem.with(os: :macos) do
        example.run
      end
    end

    context "with a macOS command" do
      let(:test_formula) do
        service_formula do
          run macos: [opt_bin/"beanstalkd", "test"]
          run_type :immediate
        end
      end

      it "returns @run data" do
        command = test_formula.service.command
        expect(command).to eq(["#{HOMEBREW_PREFIX}/opt/#{name}/bin/beanstalkd", "test"])
      end
    end

    context "with a Linux-only command" do
      let(:test_formula) do
        service_formula do
          run linux: [opt_bin/"beanstalkd", "test"]
          run_type :immediate
        end
      end

      it "returns an empty result" do
        command = test_formula.service.command
        expect(command).to be_empty
      end
    end

    context "when both OS commands are defined" do
      let(:test_formula) do
        service_formula do
          run macos: [opt_bin/"beanstalkd", "test", "macos"], linux: [opt_bin/"beanstalkd", "test", "linux"]
          run_type :immediate
        end
      end

      it "returns the macOS command" do
        command = test_formula.service.command
        expect(command).to eq(["#{HOMEBREW_PREFIX}/opt/#{name}/bin/beanstalkd", "test", "macos"])
      end
    end
  end

  describe "#to_hash" do
    let(:serialized_hash) do
      {
        environment_variables: {
          PATH: "$HOMEBREW_PREFIX/bin:$HOMEBREW_PREFIX/sbin:/usr/bin:/bin:/usr/sbin:/sbin",
        },
        run:                   [Pathname("$HOMEBREW_PREFIX/opt/formula_name/bin/beanstalkd"), "test"],
        run_type:              :immediate,
        working_dir:           "/$HOME",
        cron:                  "0 0 * * 0",
        stop_timeout:          15,
        sockets:               "tcp://0.0.0.0:80",
      }
    end

    # NOTE: The calls to `Formula.generating_hash!` and `Formula.generated_hash!`
    #       are not idempotent so they can only be used in one test.
    let!(:f) do
      service_formula do
        run [opt_bin/"beanstalkd", "test"]
        environment_variables PATH: std_service_path_env
        working_dir Dir.home
        cron "@weekly"
        stop_timeout 15
        sockets "tcp://0.0.0.0:80"
      end
    end

    it "replaces local paths with placeholders" do
      Formula.generating_hash!
      expect(f.service.to_hash).to eq(serialized_hash)
      Formula.generated_hash!
    end
  end

  describe ".from_hash" do
    let(:serialized_hash) do
      {
        "name"                  => {
          "linux" => "custom.systemd.name",
          "macos" => "custom.launchd.name",
        },
        "environment_variables" => {
          "PATH" => "$HOMEBREW_PREFIX/bin:$HOMEBREW_PREFIX/sbin:/usr/bin:/bin:/usr/sbin:/sbin",
        },
        "run"                   => ["$HOMEBREW_PREFIX/opt/formula_name/bin/beanstalkd", "test"],
        "run_type"              => "immediate",
        "working_dir"           => HOMEBREW_HOME_PLACEHOLDER,
        "keep_alive"            => { "successful_exit" => false },
      }
    end

    let(:deserialized_hash) do
      {
        name:                  {
          linux: "custom.systemd.name",
          macos: "custom.launchd.name",
        },
        environment_variables: {
          PATH: "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin",
        },
        run:                   ["#{HOMEBREW_PREFIX}/opt/formula_name/bin/beanstalkd", "test"],
        run_type:              :immediate,
        working_dir:           Dir.home,
        keep_alive:            { successful_exit: false },
      }
    end

    it "replaces placeholders with local paths" do
      expect(described_class.from_hash(serialized_hash)).to eq(deserialized_hash)
    end

    describe "run command" do
      it "handles String argument correctly" do
        expect(described_class.from_hash({
          "run" => "$HOMEBREW_PREFIX/opt/formula_name/bin/beanstalkd",
        })).to eq({
          run: "#{HOMEBREW_PREFIX}/opt/formula_name/bin/beanstalkd",
        })
      end

      it "handles Array argument correctly" do
        expect(described_class.from_hash({
          "run" => ["$HOMEBREW_PREFIX/opt/formula_name/bin/beanstalkd", "--option"],
        })).to eq({
          run: ["#{HOMEBREW_PREFIX}/opt/formula_name/bin/beanstalkd", "--option"],
        })
      end

      it "handles Hash argument correctly" do
        expect(described_class.from_hash({
          "run" => {
            "linux" => "$HOMEBREW_PREFIX/opt/formula_name/bin/beanstalkd",
            "macos" => ["$HOMEBREW_PREFIX/opt/formula_name/bin/beanstalkd", "--option"],
          },
        })).to eq({
          run: {
            linux: "#{HOMEBREW_PREFIX}/opt/formula_name/bin/beanstalkd",
            macos: ["#{HOMEBREW_PREFIX}/opt/formula_name/bin/beanstalkd", "--option"],
          },
        })
      end

      it "handles stop_timeout argument correctly" do
        expect(described_class.from_hash({
          "run"          => "$HOMEBREW_PREFIX/opt/formula_name/bin/beanstalkd",
          "stop_timeout" => 30,
        })).to eq({
          run:          "#{HOMEBREW_PREFIX}/opt/formula_name/bin/beanstalkd",
          stop_timeout: 30,
        })
      end
    end
  end

  describe "#effective_environment_variables" do
    context "when no env override file exists" do
      let(:vars) do
        f = service_formula do
          run opt_bin/"beanstalkd"
          environment_variables FOO: "BAR"
        end

        f.service.effective_environment_variables
      end

      it "returns formula vars" do
        expect(vars).to eq({ FOO: "BAR" })
      end
    end

    context "with formula vars" do
      let!(:f) do
        service_formula do
          run opt_bin/"beanstalkd"
          environment_variables FOO: "BAR"
        end
      end

      before do
        ENV["HOMEBREW_USER_CONFIG_HOME"] = mktmpdir.to_s
        services_dir = Pathname.new(ENV.fetch("HOMEBREW_USER_CONFIG_HOME")) / "services"
        services_dir.mkpath
        env_file = services_dir / "formula_name.env"
        env_file.write <<~ENV
          OLLAMA_HOST=0.0.0.0
        ENV
      end

      it "merges user env overrides" do
        vars = f.service.effective_environment_variables
        expect(vars).to eq({ FOO: "BAR", OLLAMA_HOST: "0.0.0.0" })
      end
    end

    context "with user and formula variables" do
      let!(:f) do
        service_formula do
          run opt_bin/"beanstalkd"
          environment_variables FOO: "BAR"
        end
      end

      before do
        ENV["HOMEBREW_USER_CONFIG_HOME"] = mktmpdir.to_s
        services_dir = Pathname.new(ENV.fetch("HOMEBREW_USER_CONFIG_HOME")) / "services"
        services_dir.mkpath
        env_file = services_dir / "formula_name.env"
        env_file.write <<~ENV
          FOO=QUX
        ENV
      end

      it "gives user overrides precedence" do
        vars = f.service.effective_environment_variables
        expect(vars).to eq({ FOO: "QUX" })
      end
    end

    context "with comments and blank lines in the env file" do
      let!(:f) do
        service_formula do
          run opt_bin/"beanstalkd"
          environment_variables FOO: "BAR"
        end
      end

      before do
        ENV["HOMEBREW_USER_CONFIG_HOME"] = mktmpdir.to_s
        services_dir = Pathname.new(ENV.fetch("HOMEBREW_USER_CONFIG_HOME")) / "services"
        services_dir.mkpath
        env_file = services_dir / "formula_name.env"
        env_file.write <<~ENV
          # This is a comment

          OLLAMA_HOST=0.0.0.0
          # Another comment
          OLLAMA_ORIGINS=*
        ENV
      end

      it "ignores comments and blank lines" do
        vars = f.service.effective_environment_variables
        expect(vars).to eq({ FOO: "BAR", OLLAMA_HOST: "0.0.0.0", OLLAMA_ORIGINS: "*" })
      end
    end

    context "without = and strips whitespace around =" do
      let!(:f) { service_formula { run opt_bin/"beanstalkd" } }

      before do
        ENV["HOMEBREW_USER_CONFIG_HOME"] = mktmpdir.to_s
        services_dir = Pathname.new(ENV.fetch("HOMEBREW_USER_CONFIG_HOME")) / "services"
        services_dir.mkpath
        env_file = services_dir / "formula_name.env"
        env_file.write <<~ENV
          # comment
          MALFORMED_LINE
          FOO = BAR
          BLANK_KEY = value
          KEY_WITH_NO_VALUE
          NORMAL=BAZ
          KEY_EMPTY_VALUE=
        ENV
      end

      it "skips lines", :aggregate_failures do
        expect { f.service.effective_environment_variables }.to output(/invalid line.*MALFORMED_LINE/).to_stderr
        expect { f.service.effective_environment_variables }.to output(/invalid line.*KEY_WITH_NO_VALUE/).to_stderr
        vars = f.service.effective_environment_variables
        expect(vars).to eq({ FOO: "BAR", BLANK_KEY: "value", NORMAL: "BAZ", KEY_EMPTY_VALUE: "" })
      end
    end

    context "with a service that defines environment variables" do
      let(:f) do
        service_formula do
          run [opt_bin/"beanstalkd", "test"]
          environment_variables FOO: "BAR"
        end
      end

      before do
        ENV["HOMEBREW_USER_CONFIG_HOME"] = mktmpdir.to_s
        services_dir = Pathname.new(ENV.fetch("HOMEBREW_USER_CONFIG_HOME")) / "services"
        services_dir.mkpath
        env_file = services_dir / "formula_name.env"
        env_file.write <<~ENV
          OLLAMA_HOST=0.0.0.0
        ENV
      end

      it "includes user env overrides in to_plist" do
        plist = f.service.to_plist
        expected = [
          "<key>OLLAMA_HOST</key>",
          "<string>0.0.0.0</string>",
          "<key>FOO</key>",
          "<string>BAR</string>",
        ]
        expect(plist).to include(*expected)
      end
    end

    context "with user environment overrides" do
      let!(:f) do
        service_formula do
          run opt_bin/"beanstalkd"
          environment_variables FOO: "BAR"
        end
      end

      before do
        ENV["HOMEBREW_USER_CONFIG_HOME"] = mktmpdir.to_s
        services_dir = Pathname.new(ENV.fetch("HOMEBREW_USER_CONFIG_HOME")) / "services"
        services_dir.mkpath
        env_file = services_dir / "formula_name.env"
        env_file.write <<~ENV
          OLLAMA_HOST=0.0.0.0
        ENV
      end

      it "includes overrides in to_systemd_unit" do
        unit = f.service.to_systemd_unit
        expect(unit).to include("Environment=\"FOO=BAR\"", "Environment=\"OLLAMA_HOST=0.0.0.0\"")
      end
    end

    context "with a world-writable env file" do
      let!(:f) do
        service_formula do
          run opt_bin/"beanstalkd"
          environment_variables FOO: "BAR"
        end
      end

      before do
        ENV["HOMEBREW_USER_CONFIG_HOME"] = mktmpdir.to_s
        services_dir = Pathname.new(ENV.fetch("HOMEBREW_USER_CONFIG_HOME")) / "services"
        services_dir.mkpath
        env_file = services_dir / "formula_name.env"
        env_file.write "OLLAMA_HOST=0.0.0.0"
        File.chmod 0666, env_file.to_s
      end

      it "skips the file", :aggregate_failures do
        expect { f.service.effective_environment_variables }.to output(/world-writable/).to_stderr
        vars = f.service.effective_environment_variables
        expect(vars).to eq({ FOO: "BAR" })
      end
    end

    context "with a group-writable env file" do
      let!(:f) do
        service_formula do
          run opt_bin/"beanstalkd"
          environment_variables FOO: "BAR"
        end
      end

      before do
        ENV["HOMEBREW_USER_CONFIG_HOME"] = mktmpdir.to_s
        services_dir = Pathname.new(ENV.fetch("HOMEBREW_USER_CONFIG_HOME")) / "services"
        services_dir.mkpath
        env_file = services_dir / "formula_name.env"
        env_file.write "OLLAMA_HOST=0.0.0.0"
        File.chmod 0664, env_file.to_s
      end

      it "skips the file", :aggregate_failures do
        expect { f.service.effective_environment_variables }.to output(/group-writable/).to_stderr
        vars = f.service.effective_environment_variables
        expect(vars).to eq({ FOO: "BAR" })
      end
    end

    context "with a symlink to a safe target" do
      let!(:f) do
        service_formula do
          run opt_bin/"beanstalkd"
          environment_variables FOO: "BAR"
        end
      end

      before do
        ENV["HOMEBREW_USER_CONFIG_HOME"] = mktmpdir.to_s
        services_dir = Pathname.new(ENV.fetch("HOMEBREW_USER_CONFIG_HOME")) / "services"
        services_dir.mkpath
        target = services_dir / "actual.env"
        target.write "OLLAMA_HOST=0.0.0.0"
        File.chmod 0644, target.to_s

        symlink = services_dir / "formula_name.env"
        File.symlink(target, symlink)
      end

      it "follows the symlink" do
        vars = f.service.effective_environment_variables
        expect(vars).to eq({ FOO: "BAR", OLLAMA_HOST: "0.0.0.0" })
      end
    end
  end
end
