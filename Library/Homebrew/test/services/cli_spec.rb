# typed: true
# frozen_string_literal: true

require "plist"
require "services/cli"
require "services/system"
require "services/formula_wrapper"
require "test/support/helper/services"

RSpec.describe Homebrew::Services::Cli do
  include Test::Helper::Services

  sig { returns(T.class_of(Homebrew::Services::Cli)) }
  subject(:services_cli) { described_class }

  def service_string = "service"

  def stoppable_service(**attributes)
    instance_double(Homebrew::Services::FormulaWrapper, name: "name", service_name: "sh.brew.name",
                    reset_cache!: nil, **attributes)
  end

  describe "#sudo_service_user=" do
    it "sets the user that root services run as in a new process", :integration_test do
      stdout, stderr, status = ruby_script(TEST_FIXTURE_DIR/"scripts/services_sudo_service_user.rb", "_serviced",
                                           env: { "HOMEBREW_TEST_TMPDIR" => TEST_TMPDIR })

      expect([stdout, stderr, status.success?]).to eq(["_serviced\n", "", true])
    end
  end

  describe "#bin" do
    it "outputs command name" do
      expect(services_cli.bin).to eq("brew services")
    end
  end

  describe "#running" do
    it "macOS - returns the currently running services" do
      allow(Homebrew::Services::System).to receive_messages(launchctl?: true, systemctl?: false)
      allow(Utils).to receive(:popen_read).and_return <<~EOS
        77513   50  homebrew.mxcl.php
        495     0   sh.brew.node_exporter
        1234    34  homebrew.mxcl.postgresql@14
        1235    0   sh.brew.foo,bar
      EOS
      expect(services_cli.running).to eq([
        "homebrew.mxcl.php",
        "sh.brew.node_exporter",
        "homebrew.mxcl.postgresql@14",
      ])
    end

    it "systemD - returns the currently running services" do
      allow(Homebrew::Services::System).to receive(:launchctl?).and_return(false)
      allow(Homebrew::Services::System::Systemctl).to receive(:popen_read).and_return <<~EOS
        sh.brew.php.service      loaded active running Homebrew PHP service
        homebrew.redis.service   loaded active running Homebrew Redis service
        sh.brew.foo,bar.service  loaded active running Invalid package name
        systemd-udevd.service    loaded active running Rule-based Manager for Device Events and Files
        udisks2.service          loaded active running Disk Manager
        user@1000.service        loaded active running User Manager for UID 1000
      EOS
      expect(services_cli.running).to eq(["sh.brew.php", "homebrew.redis"])
    end
  end

  describe "#check!" do
    it "checks the input does not exist" do
      expect do
        services_cli.check!([])
      end.to raise_error(UsageError,
                         "Invalid usage: Specify a formula name or use `--all`.")
    end

    it "checks the input exists" do
      service = instance_double(Homebrew::Services::FormulaWrapper, name: "name", installed?: false)
      expect do
        services_cli.check!([service])
      end.not_to raise_error
    end
  end

  describe "#kill_orphaned_services" do
    it "skips unmanaged services" do
      allow(services_cli).to receive(:running).and_return(["example_service"])
      expect do
        services_cli.kill_orphaned_services
      end.to output("Warning: Service example_service not managed by `brew services` => skipping\n").to_stderr
    end

    context "with a nonexistent service" do
      let(:service) do
        instance_double(
          service_string,
          name:                 "example_service",
          service_name:         "sh.brew.example_service",
          active_service_name:  "sh.brew.example_service",
          pid?:                 true,
          dest:                 Pathname("this_path_does_not_exist"),
          keep_alive?:          false,
          loaded_service_names: [],
        )
      end

      before do
        allow(service).to receive(:reset_cache!)
        allow(Homebrew::Services::System).to receive_messages(launchctl?: false, systemctl?: true)
        allow(Homebrew::Services::FormulaWrapper).to receive(:from).and_return(service)
        allow(services_cli).to receive(:running).and_return(["example_service"])
      end

      it "tries to kill the service and fails", :aggregate_failures do
        expect(Homebrew::Services::System::Systemctl).to receive(:quiet_run).with("stop", "sh.brew.example_service")
        expect do
          services_cli.kill_orphaned_services
        end.to output("Killing `example_service`... (might take a while)\n").to_stdout
      end
    end
  end

  describe "#remove_unused_service_files" do
    context "with unused timer files" do
      let(:path) { mktmpdir }

      let!(:active_timer) { path/"sh.brew.name.timer" }

      let!(:stale_timer) { path/"sh.brew.stale.timer" }

      before do
        active_timer.write("timer")
        stale_timer.write("timer")
        allow(Homebrew::Services::System).to receive(:path).and_return(path)
        allow(services_cli).to receive(:running).and_return(["sh.brew.name"])
      end

      it "removes the files", :aggregate_failures do
        expect do
          expect(services_cli.remove_unused_service_files).to eq([stale_timer.to_s])
        end.to output("Removing unused service file: #{stale_timer}\n").to_stdout
        expect(active_timer).to exist
        expect(stale_timer).not_to exist
      end
    end

    context "for an active timer" do
      let(:path) { mktmpdir }

      let!(:service_file) { path/"homebrew.name.service" }

      let!(:timer_file) { path/"homebrew.name.timer" }

      before do
        service_file.write("service")
        timer_file.write("timer")
        allow(Homebrew::Services::System).to receive_messages(launchctl?: false, path:, systemctl?: true)
        allow(Homebrew::Services::System::Systemctl).to receive(:quiet_run).with("status", "homebrew.name.timer")
                                                                           .and_return(true)
        allow(services_cli).to receive(:running).and_return([])
      end

      it "keeps systemd service files" do
        expect([services_cli.remove_unused_service_files, service_file.exist?, timer_file.exist?])
          .to eq([[], true, true])
      end
    end

    context "with unused canonical macOS service files" do
      let(:path) { mktmpdir }

      let!(:active_service) { path/"sh.brew.name.plist" }

      let!(:stale_service) { path/"sh.brew.stale.plist" }

      before do
        active_service.write("service")
        stale_service.write("service")
        allow(Homebrew::Services::System).to receive(:path).and_return(path)
        allow(services_cli).to receive(:running).and_return(["sh.brew.name"])
      end

      it "removes the files", :aggregate_failures do
        expect do
          expect(services_cli.remove_unused_service_files).to eq([stale_service.to_s])
        end.to output("Removing unused service file: #{stale_service}\n").to_stdout
        expect(active_service).to exist
        expect(stale_service).not_to exist
      end
    end

    context "with a loaded macOS service whose label differs from the filename" do
      let(:path) { mktmpdir }

      it "keeps the service file" do
        active_service = path/"sh.brew.name.plist"
        active_service.write <<~XML
          <?xml version="1.0" encoding="UTF-8"?>
          <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
          <plist version="1.0">
          <dict>
            <key>Label</key>
            <string>homebrew.mxcl.name</string>
          </dict>
          </plist>
        XML
        allow(Homebrew::Services::System).to receive_messages(launchctl?: true, path:)
        allow(services_cli).to receive(:running).and_return(["homebrew.mxcl.name"])

        expect([services_cli.remove_unused_service_files, active_service]).to match([be_empty, exist])
      end
    end

    context "with an arbitrary internal label" do
      let(:path) { mktmpdir }

      let(:active_service) { path/"sh.brew.name.plist" }

      before do
        active_service.write <<~XML
          <?xml version="1.0" encoding="UTF-8"?>
          <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
          <plist version="1.0">
          <dict>
            <key>Label</key>
            <string>org.example.package</string>
          </dict>
          </plist>
        XML
        allow(Homebrew::Services::System).to receive_messages(launchctl?: true, path:)
        allow(services_cli).to receive(:running).and_return([])
      end

      it "keeps a loaded macOS service file", :aggregate_failures do
        expect(Homebrew::Services::System).to receive(:launchctl_service_running?).with("org.example.package")
                                                                                  .and_return(true)

        expect(services_cli.remove_unused_service_files).to be_empty
        expect(active_service).to exist
      end
    end
  end

  describe "#run" do
    it "checks missing file causes error", :aggregate_failures do
      expect(Homebrew::Services::System).not_to receive(:root?)
      service = instance_double(Homebrew::Services::FormulaWrapper, name: "service_name")
      expect do
        services_cli.run([service], "/non/existent/path")
      end.to raise_error(UsageError, "Invalid usage: Service file /non/existent/path does not exist.")
    end

    it "checks empty targets cause no error" do
      expect(Homebrew::Services::System).not_to receive(:root?)
      services_cli.run([])
    end

    it "suggests starting the named service as root" do
      allow(services_cli).to receive(:report_service_running_or_loaded?).and_return(false)
      allow(Homebrew::Services::System).to receive(:root?).and_return(true)
      service = instance_double(service_string, name: "example_service")

      expect { services_cli.run([service]) }.to output(/`brew services start example_service`/).to_stdout
    end

    context "with a stopped launchd service for a non-root user" do
      let(:source_service_file) { write_test_file(mktmpdir/"sh.brew.name.plist", "service") }

      let(:service) do
        instance_double(
          Homebrew::Services::FormulaWrapper,
          name:                    "name",
          service_name:            "sh.brew.name",
          loaded_service_names:    [],
          pid?:                    false,
          service_startup?:        false,
          service_file_generated?: false,
          source_service_file:,
          path_dirs:               [],
        )
      end

      before do
        allow(Homebrew::Services::System).to receive_messages(
          root?:         false,
          launchctl?:    true,
          systemctl?:    false,
          launchctl:     Pathname("/bin/launchctl"),
          domain_target: "gui/501",
        )
      end

      it "bootstraps the source service file without enabling it", :aggregate_failures do
        expect(SystemCommand).to receive(:safe_system)
          .with(Pathname("/bin/launchctl"), "bootstrap", "gui/501", source_service_file)
          .once

        expect { services_cli.run([service]) }
          .to output("==> Successfully ran `name` (label: sh.brew.name)\n").to_stdout
      end
    end

    context "when the target service is running" do
      let(:expected_output) do
        "Service `example_service` already running, " \
          "use `brew services restart example_service` to restart.\n"
      end

      before { allow(Homebrew::Services::System).to receive(:launchctl?).and_return(false) }

      it "suggests restarting the service" do
        service = instance_double(
          service_string,
          name:                "example_service",
          service_name:        "sh.brew.example_service",
          active_service_name: "sh.brew.example_service",
          pid?:                true,
        )
        expect { services_cli.run([service]) }.to output(expected_output).to_stdout
      end
    end

    context "with the compatible macOS label" do
      let(:service) do
        instance_double(
          service_string,
          name:                    "name",
          service_name:            "sh.brew.name",
          service_file_generated?: true,
          service_names:           ["sh.brew.name", "homebrew.mxcl.name"],
          loaded_service_names:    ["homebrew.mxcl.name"],
          pid?:                    false,
        )
      end

      before do
        allow(Homebrew::Services::System).to receive(:launchctl?).and_return(true)
        service
      end

      it "does not run a service already loaded", :aggregate_failures do
        expect(services_cli).not_to receive(:service_load)

        expect { services_cli.run([service]) }.to output(/already loaded as `homebrew.mxcl.name`/).to_stdout
      end
    end

    context "for a generated service loaded with the legacy systemd label" do
      let(:service) do
        instance_double(
          service_string,
          name:                    "name",
          service_name:            "sh.brew.name",
          service_file_generated?: true,
          service_names:           ["sh.brew.name", "homebrew.name"],
          active_service_name:     "homebrew.name",
          loaded_service_names:    ["homebrew.name"],
          pid?:                    true,
        )
      end

      before do
        allow(Homebrew::Services::System).to receive_messages(launchctl?: false, systemctl?: true)
        service
      end

      it "reports a pending migration",
         :aggregate_failures do
        expect(services_cli).not_to receive(:service_load)

        expect do
          services_cli.run([service])
        end.to output(/already loaded as `homebrew\.name`.*migration is pending/).to_stdout
      end
    end

    context "for a stopped legacy systemd service" do
      let(:service) do
        instance_double(
          service_string,
          name:                    "name",
          service_name:            "sh.brew.name",
          service_file_generated?: true,
          service_names:           ["sh.brew.name", "homebrew.name"],
          loaded_service_names:    ["homebrew.name"],
          pid?:                    false,
        )
      end

      before do
        allow(Homebrew::Services::System).to receive_messages(launchctl?: false, systemctl?: true)
        service
      end

      it "reports a pending migration", :aggregate_failures do
        expect(services_cli).not_to receive(:service_load)

        expect do
          services_cli.run([service])
        end.to output(/already loaded as `homebrew\.name`.*migration is pending/).to_stdout
      end
    end
  end

  describe "#start" do
    it "checks missing file causes error", :aggregate_failures do
      expect(Homebrew::Services::System).not_to receive(:root?)
      service = instance_double(Homebrew::Services::FormulaWrapper, name: "service_name")
      expect do
        services_cli.start([service], "/hfdkjshksdjhfkjsdhf/fdsjghsdkjhb")
      end.to raise_error(UsageError, "Invalid usage: Service file /hfdkjshksdjhfkjsdhf/fdsjghsdkjhb does not exist.")
    end

    it "checks empty targets cause no error" do
      expect(Homebrew::Services::System).not_to receive(:root?)
      services_cli.start([])
    end

    context "when the target service has already been started" do
      let(:expected_output) do
        "Service `example_service` already started, " \
          "use `brew services restart example_service` to restart.\n"
      end

      before { allow(Homebrew::Services::System).to receive(:launchctl?).and_return(false) }

      it "suggests restarting the service" do
        service = instance_double(
          service_string,
          name:                "example_service",
          service_name:        "sh.brew.example_service",
          active_service_name: "sh.brew.example_service",
          pid?:                true,
        )
        expect { services_cli.start([service]) }.to output(expected_output).to_stdout
      end
    end
  end

  describe "#start when deciding whether to load target service" do
    let(:service) do
      instance_double(
        Homebrew::Services::FormulaWrapper,
        name:                 "name",
        service_name:         "sh.brew.name",
        loaded_service_names: [],
        pid?:                 false,
        installed?:           true,
        service_file:         instance_double(Pathname, exist?: true),
        source_service_file:  instance_double(Pathname, exist?: true),
      )
    end

    before do
      allow(services_cli).to receive(:install_service_file)
    end

    context "with a running service with the legacy label" do
      before do
        allow(Homebrew::Services::System).to receive(:launchctl?).and_return(true)
        allow(service).to receive_messages(
          active_service_name:     "homebrew.mxcl.name",
          loaded_service_names:    ["homebrew.mxcl.name"],
          service_file_generated?: true,
          service_names:           ["sh.brew.name", "homebrew.mxcl.name"],
          pid?:                    true,
        )
      end

      it "reports a pending migration", :aggregate_failures do
        expect(services_cli).not_to receive(:install_service_file)

        expected_output = "Service `name` is already loaded as `homebrew.mxcl.name`; " \
                          "a service label migration is pending. Use `brew services restart name` " \
                          "to migrate to `sh.brew.name`.\n"
        expect { services_cli.start([service]) }.to output(expected_output).to_stdout
      end
    end

    context "with a package-provided legacy label" do
      before do
        allow(Homebrew::Services::System).to receive(:launchctl?).and_return(true)
        allow(service).to receive_messages(
          active_service_name:     "homebrew.mxcl.name",
          loaded_service_names:    ["homebrew.mxcl.name"],
          service_file_generated?: false,
          service_names:           ["sh.brew.name", "homebrew.mxcl.name"],
          pid?:                    true,
        )
      end

      it "does not promise to migrate the label", :aggregate_failures do
        expect(services_cli).not_to receive(:install_service_file)

        expected_output = "Service `name` already started (label: homebrew.mxcl.name), " \
                          "use `brew services restart name` to restart.\n"
        expect { services_cli.start([service]) }.to output(expected_output).to_stdout
      end
    end

    it "installs a service file found in the keg when the formula's service file is missing" do
      allow(Homebrew::Services::System).to receive_messages(root?: false, systemctl?: false)
      allow(services_cli).to receive_messages(take_root_ownership?: false, service_load: nil)
      service_formula = formula("name", url: "https://brew.sh/name-1.0.tar.gz")
      keg_service_file = write_test_file(service_formula.prefix/"org.example.name.plist", "service")
      service_formula.opt_prefix.dirname.mkpath
      FileUtils.ln_s service_formula.prefix, service_formula.opt_prefix
      allow(service).to receive_messages(
        formula:             service_formula,
        service_file:        Pathname("sh.brew.name.plist"),
        source_service_file: instance_double(Pathname, exist?: false),
      )

      expect(services_cli).to receive(:install_service_file).with(service, keg_service_file)
      services_cli.start([service])
    end

    it "loads service for root" do
      allow(Homebrew::Services::System).to receive(:root?).and_return(true)
      allow(services_cli).to receive(:take_root_ownership?).and_return(true)
      expect(services_cli).to receive(:service_load).with(service, nil, enable: true)
      services_cli.start([service])
    end

    it "loads service for non-root user" do
      allow(Homebrew::Services::System).to receive(:root?).and_return(false)
      allow(services_cli).to receive(:take_root_ownership?).and_return(false)
      expect(services_cli).to receive(:service_load).with(service, nil, enable: true)
      services_cli.start([service])
    end

    it "loads service for root when given `--sudo-service-user`" do
      allow(Homebrew::Services::System).to receive(:root?).and_return(true)
      allow(services_cli).to receive_messages(sudo_service_user: "_serviced", take_root_ownership?: false)
      expect(services_cli).to receive(:service_load).with(service, nil, enable: true)
      services_cli.start([service])
    end

    it "does not load service for non-root user when given `--sudo-service-user`" do
      allow(Homebrew::Services::System).to receive(:root?).and_return(false)
      allow(services_cli).to receive_messages(sudo_service_user: "_serviced", take_root_ownership?: false)
      expect(services_cli).not_to receive(:service_load)
      services_cli.start([service])
    end

    context "with a target whose service file is only in its keg" do
      let(:keg_path) { mktmpdir }
      let(:keg_only_service) do
        instance_double(
          Homebrew::Services::FormulaWrapper,
          name:                 "keg",
          service_name:         "sh.brew.keg",
          loaded_service_names: [],
          pid?:                 false,
          installed?:           true,
          service_file:         Pathname("homebrew.mxcl.keg.plist"),
          source_service_file:  instance_double(Pathname, exist?: false),
          formula:              instance_double(Formula, opt_prefix: keg_path),
        )
      end

      before do
        FileUtils.touch keg_path/"homebrew.mxcl.keg.plist"
        allow(Homebrew::Services::System).to receive_messages(root?: false, systemctl?: false)
        allow(services_cli).to receive_messages(take_root_ownership?: false, service_load: "")
        allow(Keg).to receive(:for).with(keg_path)
                                   .and_return(instance_double(Keg, plist_installed?: true, to_s: keg_path.to_s))
      end

      it "does not install that file for the next target", :aggregate_failures do
        expect(services_cli).to receive(:install_service_file)
          .with(keg_only_service, keg_path/"homebrew.mxcl.keg.plist")
        expect(services_cli).to receive(:install_service_file).with(service, nil)
        services_cli.start([keg_only_service, service])
      end
    end
  end

  describe "#start with a generated launchd service for a non-root user" do
    let(:dest_dir) { mktmpdir }

    let(:service) do
      instance_double(
        Homebrew::Services::FormulaWrapper,
        name:                 "name",
        service_name:         "sh.brew.name",
        loaded_service_names: [],
        pid?:                 false,
        installed?:           true,
        source_service_file:  write_test_file(mktmpdir/"sh.brew.name.plist", "service"),
        service_contents:     "line one\nline two\n",
        dest:                 dest_dir/"sh.brew.name.plist",
        destinations:         [dest_dir/"sh.brew.name.plist"],
        dest_dir:,
        formula:              instance_double(Formula, name: "name"),
        service_startup?:     false,
        path_dirs:            [],
      )
    end

    before do
      allow(Homebrew::Services::System).to receive_messages(
        root?:         false,
        launchctl?:    true,
        systemctl?:    false,
        launchctl:     Pathname("/bin/launchctl"),
        domain_target: "gui/501",
      )
      allow(SystemCommand).to receive(:safe_system)
    end

    it "suggests restarting a service loaded under its current label between runs", :aggregate_failures do
      allow(service).to receive(:loaded_service_names).and_return([service.service_name])
      expect(services_cli).not_to receive(:install_service_file)
      expect(services_cli).not_to receive(:service_load)

      expect { services_cli.start([service]) }
        .to output("Service `name` already loaded, use `brew services restart name` to restart.\n").to_stdout
    end

    it "prints the generated service file when verbose" do
      expect { services_cli.start([service], verbose: true) }.to output(
        "==> Generated service file for name:\n   line one\n   line two\n   \n\n" \
        "==> Successfully started `name` (label: sh.brew.name)\n",
      ).to_stdout
    end

    it "does not print the generated service file by default" do
      expect { services_cli.start([service]) }
        .to output("==> Successfully started `name` (label: sh.brew.name)\n").to_stdout
    end
  end

  describe "#stop" do
    it "checks empty targets cause no error" do
      expect(Homebrew::Services::System).not_to receive(:root?)
      services_cli.stop([])
    end

    def expect_stopped_label(service, no_wait: false)
      expect { services_cli.stop([service], no_wait:) }
        .to output(/Successfully stopped `name` \(label: homebrew\.name\)/).to_stdout
    end

    def expect_timer_stop
      %w[homebrew.name.timer homebrew.name].each do |label|
        expect(Homebrew::Services::System::Systemctl).to receive(:quiet_run).with("stop",
                                                                                  label).ordered.and_return(true)
      end
    end

    def expect_systemctl_reload(*args)
      expect(Homebrew::Services::System::Systemctl).to receive(:run).with(*args, "daemon-reload")
    end

    context "with a loaded compatible timer" do
      let(:service) do
        instance_double(
          Homebrew::Services::FormulaWrapper,
          name:                 "name",
          service_name:         "sh.brew.name",
          service_names:        ["sh.brew.name", "homebrew.name"],
          loaded_service_names: ["homebrew.name"],
          timed?:               true,
          pid?:                 false,
        )
      end

      before do
        allow(Homebrew::Services::System).to receive(:systemctl?).and_return(true)
        allow(service).to receive(:loaded?).and_return(true, false)
        allow(service).to receive(:reset_cache!)
      end

      it "stops compatible systemd timers before services when kept", :aggregate_failures do
        expect_timer_stop
        expect { services_cli.stop([service], keep: true) }.to output(/Successfully stopped `name`/).to_stdout
      end
    end

    def expect_systemctl_disable(*args)
      expect(Homebrew::Services::System::Systemctl).to receive(:quiet_run).with("disable", *args).and_return(true)
    end

    context "with a timed service being removed" do
      let(:service) do
        stoppable_service(
          service_names:        ["sh.brew.name", "homebrew.name"],
          loaded_service_names: ["sh.brew.name"],
          destinations:         [service_dest],
          timed?:               true,
          timer_destinations:   [timer_dest],
          pid?:                 false,
        )
      end

      let(:dest_dir) { mktmpdir }

      let(:service_dest) { write_test_file(dest_dir/"sh.brew.name.service", "service") }

      let(:timer_dest) { write_test_file(dest_dir/"sh.brew.name.timer", "timer") }

      before do
        allow(Homebrew::Services::System).to receive(:systemctl?).and_return(true)
        allow(service).to receive(:loaded?).and_return(true, false)
      end

      it "stops and removes timed systemd timer files", :aggregate_failures do
        expect_systemctl_disable "--now", "sh.brew.name.timer"
        expect_systemctl_disable "--now", "sh.brew.name"
        expect_systemctl_reload
        expect { services_cli.stop([service]) }.to output(/Successfully stopped `name`/).to_stdout
        expect(timer_dest).not_to exist
      end
    end

    context "with a loaded compatible label" do
      let(:service) do
        stoppable_service(
          service_names:        ["sh.brew.name", "homebrew.name"],
          loaded_service_names: ["homebrew.name"],
          destinations:,
          timed?:               false,
          pid?:                 false,
        )
      end

      let(:dest_dir) { mktmpdir }

      let(:destinations) { [dest_dir/"sh.brew.name.service", dest_dir/"homebrew.name.service"] }

      before do
        allow(Homebrew::Services::System).to receive_messages(launchctl?: false, systemctl?: true)
        destinations.each { |destination| destination.write("service") }
        allow(service).to receive(:loaded?).and_return(true, false)
      end

      it "stops and removes the compatible systemd service label", :aggregate_failures do
        expect_systemctl_disable "--now", "homebrew.name"
        expect_systemctl_disable "sh.brew.name.service"
        expect_systemctl_reload
        expect_stopped_label(service)
        expect(destinations).not_to include(an_object_satisfying(&:exist?))
      end
    end

    context "with a failed systemd stop" do
      let(:destination) { mktmpdir/"homebrew.name.service" }

      let(:service) do
        instance_double(
          Homebrew::Services::FormulaWrapper,
          name:                 "name",
          service_name:         "sh.brew.name",
          service_names:        ["sh.brew.name", "homebrew.name"],
          loaded_service_names: ["homebrew.name"],
          destinations:         [destination],
          timed?:               false,
          pid?:                 false,
        )
      end

      before do
        allow(Homebrew::Services::System).to receive_messages(launchctl?: false, systemctl?: true)
        destination.write("service")
        allow(service).to receive_messages(loaded?: true, reset_cache!: nil)
      end

      it "preserves a compatible systemd service file when stopping fails", :aggregate_failures do
        expect(Homebrew::Services::System::Systemctl).to receive(:quiet_run).with("disable", "--now", "homebrew.name")
                                                                            .and_return(false)
        expect(Homebrew::Services::System::Systemctl).not_to receive(:run)
        expect { services_cli.stop([service]) }.to output(/Unable to stop `name` \(label: homebrew\.name\)/).to_stderr
        expect(destination).to exist
      end
    end

    context "with an accepted asynchronous stop" do
      let(:destination) { mktmpdir/"homebrew.name.service" }

      let(:service) do
        instance_double(
          Homebrew::Services::FormulaWrapper,
          name:                 "name",
          service_name:         "sh.brew.name",
          service_names:        ["sh.brew.name", "homebrew.name"],
          loaded_service_names: ["homebrew.name"],
          destinations:         [destination],
          timed?:               false,
          pid?:                 true,
        )
      end

      before do
        allow(Homebrew::Services::System).to receive_messages(launchctl?: false, systemctl?: true)
        destination.write("service")
        allow(service).to receive_messages(loaded?: true, reset_cache!: nil)
      end

      it "cleans up after an accepted asynchronous systemd stop", :aggregate_failures do
        expect(Homebrew::Services::System::Systemctl)
          .to receive(:quiet_run).with("--no-block", "disable", "--now", "homebrew.name").and_return(true)
        expect_systemctl_reload("--no-block")
        expect_stopped_label(service, no_wait: true)
        expect(destination).not_to exist
      end
    end

    context "with a compatible service without a service file" do
      let(:service) do
        stoppable_service(
          service_names:         ["sh.brew.name", "homebrew.name"],
          active_service_name:   "homebrew.name",
          loaded_service_names:  [],
          service_file_present?: false,
          timed?:                true,
        )
      end

      before do
        allow(Homebrew::Services::System).to receive_messages(launchctl?: false, systemctl?: true)
        allow(service).to receive(:loaded?).and_return(false)
        allow(service).to receive(:pid?).and_return(true, false)
      end

      it "stops a compatible systemd service whose timer is inactive", :aggregate_failures do
        expect_timer_stop
        expect { services_cli.stop([service], keep: true) }
          .to output(/Successfully stopped `name` \(label: homebrew\.name\)/).to_stdout
      end
    end

    context "with two compatible launchd labels" do
      let(:labels) { %w[sh.brew.name homebrew.mxcl.name] }

      let(:dest_dir) { mktmpdir }

      let(:destinations) { labels.map { |label| write_test_file(dest_dir/"#{label}.plist", "service") } }

      let(:service) do
        stoppable_service(
          service_names:        labels,
          loaded_service_names: labels,
          destinations:,
          pid?:                 false,
        )
      end

      let(:launchctl) { Pathname("/bin/launchctl") }

      before do
        allow(Homebrew::Services::System).to receive_messages(
          launchctl?:               true,
          systemctl?:               false,
          launchctl:                Pathname("/bin/launchctl"),
          candidate_domain_targets: ["gui/501"],
        )
        allow(service).to receive(:loaded?).and_return(true, false)
        labels.each do |label|
          allow(Homebrew::Services::System).to receive(:launchctl_service_running?).with(label).and_return(true,
                                                                                                           false)
        end
      end

      it "stops and removes both compatible macOS service labels", :aggregate_failures do
        labels.each do |label|
          expect(SystemCommand).to receive(:quiet_system).with(launchctl, "bootout", "gui/501/#{label}")
        end
        expect { services_cli.stop([service], no_wait: true) }.to output(/Successfully stopped `name`/).to_stdout
        expect(destinations).not_to include(an_object_satisfying(&:exist?))
      end
    end

    context "with a service that is neither loaded nor running" do
      let(:destination) { write_test_file(mktmpdir/"sh.brew.name.plist", "service") }

      let(:launchctl) { Pathname("/bin/launchctl") }

      def unloaded_service(**attributes)
        stoppable_service(
          loaded?:       false,
          pid?:          false,
          destinations:  [destination],
          service_names: ["sh.brew.name", "homebrew.mxcl.name"],
          **attributes,
        )
      end

      before do
        allow(Homebrew::Services::System).to receive_messages(
          root?:         false,
          launchctl?:    true,
          systemctl?:    false,
          launchctl:,
          domain_target: "gui/501",
        )
      end

      it "removes its service file and suggests sudo when another user started it", :aggregate_failures do
        service = unloaded_service(service_file_present?: true, owner: "root")

        expect { services_cli.stop([service]) }
          .to output("Error: Service `name` is started as `root`. Try:\n  sudo brew services stop name\n").to_stderr
          .and raise_error(SystemExit)
        expect(destination).not_to exist
      end

      it "reports the label that launchctl booted out", :aggregate_failures do
        expect(SystemCommand).to receive(:quiet_system).with(launchctl, "bootout", "gui/501/sh.brew.name")
                                                       .and_return(false)
        expect(SystemCommand).to receive(:quiet_system).with(launchctl, "bootout", "gui/501/homebrew.mxcl.name")
                                                       .and_return(true)

        expect { services_cli.stop([unloaded_service(service_file_present?: false)]) }
          .to output("==> Successfully stopped `name` (label: homebrew.mxcl.name)\n").to_stdout
      end

      it "warns that the service is not started and keeps its service file when asked", :aggregate_failures do
        allow(SystemCommand).to receive(:quiet_system).and_return(false)

        expect { services_cli.stop([unloaded_service(service_file_present?: false)], keep: true) }
          .to output("Warning: Service `name` is not started.\n").to_stderr
        expect(destination).to exist
      end
    end

    context "when waiting for a launchd service to stop" do
      let(:launchctl) { Pathname("/bin/launchctl") }

      let(:service) do
        stoppable_service(
          service_names:        ["sh.brew.name"],
          loaded_service_names: ["sh.brew.name"],
          destinations:         [],
          loaded?:              true,
          pid?:                 false,
        )
      end

      def expect_bootout(exit_status)
        expect(SystemCommand).to receive(:run)
          .with(launchctl, args: ["bootout", "gui/501/sh.brew.name"], print_stderr: false, debug: false,
                           verbose: false)
          .and_return(instance_double(SystemCommand::Result, exit_status:))
      end

      before do
        allow(Homebrew::Services::System).to receive_messages(
          launchctl?:               true,
          systemctl?:               false,
          launchctl:,
          candidate_domain_targets: ["gui/501"],
        )
      end

      it "stops waiting when launchd no longer knows the service", :aggregate_failures do
        allow(Homebrew::Services::System).to receive(:launchctl_service_running?).and_return(true, false)
        expect_bootout(Errno::ESRCH::Errno).once
        expect(services_cli).not_to receive(:sleep)

        expect { services_cli.stop([service]) }
          .to output(/Successfully stopped `name` \(label: sh\.brew\.name\)/).to_stdout
      end

      it "stops waiting once the service is no longer running", :aggregate_failures do
        allow(Homebrew::Services::System).to receive(:launchctl_service_running?).and_return(true, false)
        expect_bootout(0).once
        expect(services_cli).not_to receive(:sleep)

        expect { services_cli.stop([service]) }
          .to output(/Successfully stopped `name` \(label: sh\.brew\.name\)/).to_stdout
      end

      it "gives up after the maximum wait and asks launchctl to stop the service", :aggregate_failures do
        allow(Homebrew::Services::System).to receive(:launchctl_service_running?).and_return(true)
        expect_bootout(Errno::EINPROGRESS::Errno).twice
        expect(services_cli).to receive(:sleep).with(1).once
        expect(SystemCommand).to receive(:quiet_system).with(launchctl, "stop", "sh.brew.name")

        expect { services_cli.stop([service], max_wait: 1) }
          .to output(/Unable to stop `name` \(label: sh\.brew\.name\)/).to_stderr
      end
    end

    context "when its label remains loaded" do
      let(:destination) { mktmpdir/"sh.brew.name.plist" }

      let(:service) do
        instance_double(
          Homebrew::Services::FormulaWrapper,
          name:                 "name",
          service_name:         "sh.brew.name",
          service_names:        ["sh.brew.name", "homebrew.mxcl.name"],
          loaded_service_names: ["org.example.package"],
          destinations:         [destination],
          pid?:                 false,
        )
      end

      before do
        allow(Homebrew::Services::System).to receive_messages(
          launchctl?:                 true,
          systemctl?:                 false,
          launchctl:                  Pathname("/bin/launchctl"),
          candidate_domain_targets:   ["gui/501"],
          launchctl_service_running?: true,
        )
        allow(SystemCommand).to receive(:quiet_system).and_return(false)

        destination.write("service")

        allow(service).to receive(:loaded?) { destination.exist? }
        allow(service).to receive(:reset_cache!)
      end

      it "reports and preserves a package plist", :aggregate_failures do
        expect do
          services_cli.stop([service], no_wait: true)
        end.to output(/Unable to stop `name` \(label: org\.example\.package\)/).to_stderr
        expect(destination).to exist
      end
    end
  end

  describe "#kill" do
    it "checks empty targets cause no error" do
      expect(Homebrew::Services::System).not_to receive(:root?)
      services_cli.kill([])
    end

    it "prints a message if service is not running" do
      expected_output = "Service `example_service` is not started.\n"
      service = instance_double(service_string, name: "example_service", pid?: false)
      expect do
        services_cli.kill([service])
      end.to output(expected_output).to_stdout
    end

    it "prints a message if service is set to keep alive" do
      expected_output = "Service `example_service` is set to automatically restart and can't be killed.\n"
      service = instance_double(service_string, name: "example_service", pid?: true, keep_alive?: true)
      expect do
        services_cli.kill([service])
      end.to output(expected_output).to_stdout
    end

    context "with a compatible macOS label" do
      let(:service) do
        instance_double(
          service_string,
          name:                 "name",
          service_name:         "sh.brew.name",
          keep_alive?:          false,
          loaded_service_names: ["homebrew.mxcl.name"],
        )
      end

      before do
        allow(service).to receive(:pid?).and_return(true, false)
        allow(service).to receive(:reset_cache!)
        allow(Homebrew::Services::System).to receive_messages(
          launchctl:                  "/bin/launchctl",
          launchctl?:                 true,
          launchctl_service_running?: true,
          systemctl?:                 false,
        )
      end

      it "reports the label killed and stops after success", :aggregate_failures do
        expect(SystemCommand).to receive(:quiet_system).with("/bin/launchctl", "stop", "homebrew.mxcl.name")
                                                       .and_return(true)
        expect do
          services_cli.kill([service])
        end.to output(/Successfully killed `name` \(label: homebrew\.mxcl\.name\)/).to_stdout
      end
    end

    context "with a compatible systemd label" do
      let(:service) do
        instance_double(
          service_string,
          name:                 "name",
          service_name:         "sh.brew.name",
          keep_alive?:          false,
          loaded_service_names: ["homebrew.name"],
        )
      end

      before do
        allow(service).to receive(:pid?).and_return(true, false)
        allow(service).to receive(:reset_cache!)
        allow(Homebrew::Services::System).to receive_messages(launchctl?: false, systemctl?: true)
      end

      it "reports the label that was killed", :aggregate_failures do
        expect(Homebrew::Services::System::Systemctl).to receive(:quiet_run).with("stop", "homebrew.name")
                                                                            .and_return(true)

        expect do
          services_cli.kill([service])
        end.to output(/Successfully killed `name` \(label: homebrew\.name\)/).to_stdout
      end
    end

    context "with an inactive timer" do
      let(:service) do
        instance_double(
          service_string,
          name:                 "name",
          service_name:         "sh.brew.name",
          active_service_name:  "homebrew.name",
          keep_alive?:          false,
          loaded_service_names: [],
        )
      end

      before do
        allow(service).to receive(:pid?).and_return(true, false)
        allow(service).to receive(:reset_cache!)
        allow(Homebrew::Services::System).to receive_messages(launchctl?: false, systemctl?: true)
      end

      it "kills the compatible systemd service", :aggregate_failures do
        expect(Homebrew::Services::System::Systemctl).to receive(:quiet_run).with("stop", "homebrew.name")
                                                                            .and_return(true)

        expect do
          services_cli.kill([service])
        end.to output(/Successfully killed `name` \(label: homebrew\.name\)/).to_stdout
      end
    end
  end

  describe "#take_root_ownership?" do
    it "returns false when given non-root user" do
      allow(Homebrew::Services::System).to receive(:root?).and_return(false)
      service = instance_double(Homebrew::Services::FormulaWrapper)
      expect(services_cli.take_root_ownership?(service)).to be(false)
    end

    it "returns false when given `--sudo-service-user`" do
      allow(Homebrew::Services::System).to receive(:root?).and_return(true)
      allow(services_cli).to receive(:sudo_service_user).and_return("_serviced")
      service = instance_double(Homebrew::Services::FormulaWrapper)
      expect(services_cli.take_root_ownership?(service)).to be(false)
    end

    it "explains the trust required for root services" do
      allow(Homebrew::Services::System).to receive_messages(root?: true, systemctl?: true)
      allow(services_cli).to receive_messages(chown: nil, chmod: nil)
      service_formula = formula(url: "https://example.com/test-1.0.tar.gz")
      service = instance_double(Homebrew::Services::FormulaWrapper, formula: service_formula)

      expect do
        services_cli.take_root_ownership?(service)
      end.to output(/services if you trust all users who can write to your Homebrew installation\./).to_stderr
    end

    context "when run as root with launchctl" do
      let(:dest) { mktmpdir/"sh.brew.testball.plist" }

      let(:service) do
        instance_double(
          Homebrew::Services::FormulaWrapper,
          name:    "testball",
          dest:,
          formula: formula("testball", url: "https://brew.sh/testball-1.0.tar.gz"),
        )
      end

      before do
        require "plist"
        allow(Homebrew::Services::System).to receive_messages(root?: true, systemctl?: false, launchctl?: true)
        allow(services_cli).to receive_messages(chown: nil, chmod: nil)
      end

      it "takes ownership of the service file, its program and the program's directory", :aggregate_failures do
        program = write_test_file(mktmpdir/"bin/testball", "").realpath
        dest.write({ "ProgramArguments" => [program.to_s, "--daemon"] }.to_plist)
        root_paths = [program.parent, program]

        expect(services_cli).to receive(:chown).with("root", "admin", dest)
        expect(services_cli).to receive(:chown).with("root", "admin", root_paths)
        expect(services_cli).to receive(:chmod).with("+t", root_paths)
        expect { expect(services_cli.take_root_ownership?(service)).to be(true) }
          .to output(/Taking root:admin ownership of some testball paths:\n  #{program.parent}\n  #{program}\n/)
          .to_stderr
      end

      it "falls back to the plist's Program and warns when it does not exist", :aggregate_failures do
        dest.write({ "Program" => "/nonexistent/testball" }.to_plist)

        expect(services_cli).to receive(:chown).with("root", "admin", [])
        expect { expect(services_cli.take_root_ownership?(service)).to be(true) }
          .to output(%r{testball: the Program does not exist:\n  /nonexistent/testball\n}).to_stderr
      end

      it "warns when the first ProgramArguments value does not exist" do
        dest.write({ "ProgramArguments" => ["/nonexistent/testball"] }.to_plist)

        expect { services_cli.take_root_ownership?(service) }
          .to output(/testball: the first ProgramArguments value does not exist:/).to_stderr
      end

      it "only takes ownership of the service file when its plist cannot be parsed", :aggregate_failures do
        dest.write("<plist><date>not a date</date></plist>")

        expect(services_cli).to receive(:chown).with("root", "admin", dest).once
        expect(services_cli).not_to receive(:chmod)
        expect(services_cli.take_root_ownership?(service)).to be(false)
      end
    end
  end

  describe "#install_service_file" do
    it "checks service is installed" do
      service = instance_double(Homebrew::Services::FormulaWrapper, name: "name", installed?: false)
      expect do
        services_cli.install_service_file(service, nil)
      end.to raise_error(UsageError, "Invalid usage: Formula `name` is not installed.")
    end

    describe "service file lookup" do
      let(:service) do
        instance_double(
          Homebrew::Services::FormulaWrapper,
          name:                "name",
          installed?:          true,
          service_file:        instance_double(Pathname, exist?: false),
          source_service_file: instance_double(Pathname, exist?: false),
        )
      end

      let(:dest) { mktmpdir/"sh.brew.name.plist" }
      let(:file) { mktmpdir/"org.example.name.plist" }

      before do
        allow(Homebrew::Services::System).to receive_messages(launchctl?: true, systemctl?: false)
        allow(service).to receive_messages(service_name: "sh.brew.name", dest:, destinations: [dest],
                                           dest_dir: dest.dirname)
      end

      it "checks that the service file exists" do
        expect { services_cli.install_service_file(service, nil) }.to raise_error(
          UsageError,
          "Invalid usage: Formula `name` has not implemented #plist, #service or provided a locatable service file.",
        )
      end

      it "installs a given service file when the formula provides none" do
        file.write("keg service")

        services_cli.install_service_file(service, file)

        expect(dest.read).to eq("keg service")
      end

      it "sets the service user in a given service file", :aggregate_failures do
        allow(services_cli).to receive(:sudo_service_user).and_return("_serviced")
        file.write({ "Label" => "org.example.name" }.to_plist)

        expect { services_cli.install_service_file(service, file) }
          .to output(/Setting username in sh\.brew\.name to: _serviced/).to_stdout
        expect(Plist.parse_xml(dest.read, marshal: false))
          .to eq({ "Label" => "org.example.name", "UserName" => "_serviced" })
      end

      it "rejects a given service file that the service user cannot be set in" do
        allow(services_cli).to receive(:sudo_service_user).and_return("_serviced")
        file.write("keg service")

        expect { services_cli.install_service_file(service, file) }
          .to raise_error(UsageError, /`--sudo-service-user` needs `--file` to be an XML property list\./)
      end
    end

    it "installs the given service file instead of the formula's service" do
      allow(Homebrew::Services::System).to receive_messages(launchctl?: true, systemctl?: false)
      dest_dir = mktmpdir/"LaunchAgents"
      service = instance_double(
        Homebrew::Services::FormulaWrapper,
        name:                "name",
        service_name:        "sh.brew.name",
        installed?:          true,
        source_service_file: write_test_file(mktmpdir/"sh.brew.name.plist", "service"),
        dest:                dest_dir/"sh.brew.name.plist",
        destinations:        [dest_dir/"sh.brew.name.plist"],
        dest_dir:,
      )

      services_cli.install_service_file(service, write_test_file(mktmpdir/"custom.plist", "custom service"))

      expect((dest_dir/"sh.brew.name.plist").read).to eq("custom service")
    end

    context "with compatible macOS service files" do
      let(:dest_dir) { mktmpdir }

      let(:primary_dest) { dest_dir/"sh.brew.name.plist" }

      let(:compatible_dest) { dest_dir/"homebrew.mxcl.name.plist" }

      before do
        allow(Homebrew::Services::System).to receive_messages(launchctl?: true, systemctl?: false)

        source_dir = mktmpdir
        dest_dir
        service_file = source_dir/"homebrew.mxcl.name.plist"
        primary_dest
        compatible_dest
        service_file.write("service")
        primary_dest.write("old service")
        compatible_dest.write("compatible service")
        service = instance_double(
          Homebrew::Services::FormulaWrapper,
          name:                "name",
          service_name:        "sh.brew.name",
          installed?:          true,
          source_service_file: service_file,
          service_contents:    "service",
          dest:                primary_dest,
          destinations:        [primary_dest, compatible_dest],
          dest_dir:,
        )

        services_cli.install_service_file(service, nil)
      end

      it "removes the files before installing" do
        expect([primary_dest.read, compatible_dest.exist?]).to eq(["service", false])
      end
    end

    context "with a replacement systemd service" do
      let(:dest_dir) { mktmpdir }

      let(:primary_dest) { write_test_file(dest_dir/"sh.brew.name.service", "old service") }

      let(:compatible_dest) { write_test_file(dest_dir/"homebrew.name.service", "compatible service") }

      let(:service) do
        source_dir = mktmpdir
        service_file = write_test_file(source_dir/"homebrew.name.service", "service")
        instance_double(
          Homebrew::Services::FormulaWrapper,
          name:                "name",
          service_name:        "sh.brew.name",
          installed?:          true,
          source_service_file: service_file,
          service_contents:    "service",
          dest:                primary_dest,
          destinations:        [primary_dest, compatible_dest],
          dest_dir:,
          timed?:              false,
        )
      end

      before do
        allow(Homebrew::Services::System).to receive_messages(launchctl?: false, systemctl?: true)
        allow(Homebrew::Services::System::Systemctl).to receive(:quiet_run).and_return(true)
        allow(Homebrew::Services::System::Systemctl).to receive(:run).with("daemon-reload")
      end

      it "disables compatible systemd service files before replacing them", :aggregate_failures do
        expect(Homebrew::Services::System::Systemctl).to receive(:quiet_run).with("disable", "homebrew.name.service")
        services_cli.install_service_file(service, nil)
        expect([primary_dest.read, compatible_dest.exist?]).to eq(["service", false])
      end
    end

    context "with a timed systemd service" do
      let(:dest_dir) { mktmpdir }

      let(:compatible_timer_dest) { write_test_file(dest_dir/"homebrew.name.timer", "old timer") }

      let(:service) do
        source_dir = mktmpdir
        service_file = write_test_file(source_dir/"sh.brew.name.service", "service")
        timer_file = write_test_file(source_dir/"sh.brew.name.timer", "legacy timer")
        instance_double(
          Homebrew::Services::FormulaWrapper,
          name:                "name",
          service_name:        "sh.brew.name",
          installed?:          true,
          service_file:,
          source_service_file: service_file,
          service_contents:    "service",
          dest:                dest_dir/service_file.basename,
          destinations:        [dest_dir/service_file.basename],
          dest_dir:,
          timed?:              true,
          timer_file:,
          timer_contents:      "timer",
          timer_dest:          dest_dir/timer_file.basename,
          timer_destinations:  [dest_dir/timer_file.basename, compatible_timer_dest],
        )
      end

      before do
        allow(Homebrew::Services::System).to receive(:systemctl?).and_return(true)
        allow(Homebrew::Services::System::Systemctl).to receive(:run).with("daemon-reload")
      end

      it "installs timed systemd timer files", :aggregate_failures do
        expect(Homebrew::Services::System::Systemctl).to receive(:quiet_run).with("disable", "homebrew.name.timer")
                                                                            .and_return(true)
        services_cli.install_service_file(service, nil)
        expect([service.timer_dest.read, compatible_timer_dest.exist?]).to eq(["timer", false])
      end
    end

    context "when given `--sudo-service-user`" do
      let(:dest_dir) { mktmpdir }
      let(:plist_xml) do
        <<~XML
          <?xml version="1.0" encoding="UTF-8"?>
          <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
          <plist version="1.0">
          <dict>
            <key>Label</key>
            <string>homebrew.test</string>
            <key>ProgramArguments</key>
            <array>
              <string>/opt/homebrew/opt/test/bin/test</string>
            </array>
          </dict>
          </plist>
        XML
      end
      let(:service) do
        source_dir = mktmpdir
        service_file = source_dir/"homebrew.test.plist"
        service_file.write(plist_xml)
        instance_double(
          Homebrew::Services::FormulaWrapper,
          name:                "name",
          service_name:        "homebrew.test",
          installed?:          true,
          service_file:,
          source_service_file: service_file,
          service_contents:    plist_xml,
          dest:                dest_dir/"homebrew.test.plist",
          destinations:        [dest_dir/"homebrew.test.plist"],
          dest_dir:,
        )
      end

      before do
        allow(Homebrew::Services::System).to receive_messages(launchctl?: true, systemctl?: false)
        allow(services_cli).to receive(:sudo_service_user).and_return("_serviced")
      end

      it "prints the given username" do
        expect do
          services_cli.install_service_file(service, nil)
        end.to output(/Setting username in homebrew\.test to: _serviced/).to_stdout
      end

      it "sets username in the generated plist" do
        services_cli.install_service_file(service, nil)
        expect(service.dest.read).to include("<key>UserName</key>", "<string>_serviced</string>")
      end
    end
  end

  describe "#systemd_load" do
    let(:bindir) { mktmpdir }
    let(:log) { bindir/"systemctl.log" }

    before do
      (bindir/"systemctl").write <<~SH
        #!/bin/sh
        printf '%s\\n' "$*" >> "#{log}"
      SH
      (bindir/"systemctl").chmod 0755
      reset_services_memoization!
    end

    it "checks non-enabling run" do
      with_env(PATH: bindir.to_s) do
        services_cli.systemd_load(
          instance_double(Homebrew::Services::FormulaWrapper, service_name: "name", timed?: false),
          enable: false,
        )
      end

      expect(log.read).to eq("--user start name\n")
    end

    it "checks enabling run" do
      with_env(PATH: bindir.to_s) do
        services_cli.systemd_load(
          instance_double(Homebrew::Services::FormulaWrapper, service_name: "name", timed?: false),
          enable: true,
        )
      end

      expect(log.read).to eq <<~EOS
        --user start name
        --user enable name
      EOS
    end

    it "checks enabling timed run" do
      with_env(PATH: bindir.to_s) do
        services_cli.systemd_load(
          instance_double(
            Homebrew::Services::FormulaWrapper,
            service_name: "name",
            timed?:       true,
            timer_name:   "name.timer",
          ),
          enable: true,
        )
      end

      expect(log.read).to eq <<~EOS
        --user start name
        --user start name.timer
        --user enable name.timer
      EOS
    end
  end

  describe "#launchctl_load" do
    let(:bindir) { mktmpdir }
    let(:log) { bindir/"launchctl.log" }

    before do
      (bindir/"launchctl").write <<~SH
        #!/bin/sh
        printf '%s\\n' "$*" >> "#{log}"
      SH
      (bindir/"launchctl").chmod 0755
      reset_services_memoization!
    end

    after { reset_services_memoization! }

    it "checks non-enabling run" do
      with_env(PATH: bindir.to_s) do
        services_cli.launchctl_load(
          instance_double(Homebrew::Services::FormulaWrapper, service_name: "name"),
          file:   "a",
          enable: false,
        )
      end

      expect(log.read).to eq("bootstrap #{Homebrew::Services::System.domain_target} a\n")
    end

    it "checks enabling run" do
      with_env(PATH: bindir.to_s) do
        services_cli.launchctl_load(instance_double(Homebrew::Services::FormulaWrapper, service_name: "name"),
                                    file:   "a",
                                    enable: true)
      end

      expect(log.read).to eq <<~EOS
        enable #{Homebrew::Services::System.domain_target}/name
        bootstrap #{Homebrew::Services::System.domain_target} a
      EOS
    end

    it "enables the label declared by a package-provided plist" do
      service_file = bindir/"package.plist"
      service_file.write <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>Label</key>
          <string>org.example.package</string>
        </dict>
        </plist>
      XML

      ENV["PATH"] = bindir.to_s
      loaded_name = services_cli.launchctl_load(
        instance_double(Homebrew::Services::FormulaWrapper, service_name: "sh.brew.package"),
        file:   service_file,
        enable: true,
      )

      expect([loaded_name, log.read]).to eq([
        "org.example.package",
        <<~EOS,
          enable #{Homebrew::Services::System.domain_target}/org.example.package
          bootstrap #{Homebrew::Services::System.domain_target} #{service_file}
        EOS
      ])
    end
  end

  describe "#service_load" do
    def expect_service_manager(launchctl: false, systemctl: false)
      expect(Homebrew::Services::System).to receive(:launchctl?).once.and_return(launchctl)
      if launchctl
        expect(Homebrew::Services::System).not_to receive(:systemctl?)
      else
        expect(Homebrew::Services::System).to receive(:systemctl?).once.and_return(systemctl)
      end
    end

    def service_to_load(startup: false, **attributes)
      instance_double(Homebrew::Services::FormulaWrapper, name: "name", service_name: "service.name",
                      service_startup?: startup, **attributes)
    end

    def load_service(service, enable: false)
      services_cli.service_load(service, nil, enable:)
    end

    it "checks non-root for login", :aggregate_failures do
      expect_service_manager
      expect(Homebrew::Services::System).to receive(:root?).once.and_return(true)
      expect do
        load_service(service_to_load)
      end.to output("==> Successfully ran `name` (label: service.name)\n").to_stdout
    end

    it "checks root for startup", :aggregate_failures do
      expect_service_manager
      expect(Homebrew::Services::System).to receive(:root?).twice.and_return(false)
      expect do
        load_service(service_to_load(startup: true))
      end.to output("==> Successfully ran `name` (label: service.name)\n").to_stdout
    end

    it "warns root for login without `--sudo-service-user`", :aggregate_failures do
      expect_service_manager
      expect(Homebrew::Services::System).to receive(:root?).once.and_return(true)
      expect { load_service(service_to_load, enable: true) }.to output(<<~EOS).to_stderr
        Warning: `name` must be run as non-root to start at user login.
        The service will run as root unless configured otherwise.
      EOS
    end

    context "with an explicit service user" do
      before do
        allow(services_cli).to receive(:sudo_service_user).and_return("_serviced")
        allow(Homebrew::Services::System).to receive(:user_exists?).with("_serviced").and_return(true)
      end

      it "does not warn root for login when given `--sudo-service-user`", :aggregate_failures do
        expect_service_manager
        expect(Homebrew::Services::System).to receive(:root?).twice.and_return(true)
        expect { load_service(service_to_load, enable: true) }
          .not_to output(/must be run as non-root to start at user login\./).to_stderr
      end
    end

    it "errors then exits when given a `--sudo-service-user` which does not exist", :aggregate_failures do
      allow(services_cli).to receive(:sudo_service_user).and_return("not_a_real_user")
      expect(Homebrew::Services::System).to receive(:user_exists?).with("not_a_real_user").and_return(false)
      expect { load_service(service_to_load, enable: true) }
        .to output(/Error: Cannot start `name` as `not_a_real_user` is not a user!/).to_stderr
                                                                                    .and raise_error(SystemExit)
    end

    context "with a valid sudo service user" do
      let(:service) do
        service_to_load(
          source_service_file: instance_double(Pathname, exist?: false),
          path_dirs:           [],
        )
      end

      before { allow(services_cli).to receive(:sudo_service_user).and_return("_serviced") }

      it "continues loading when given a `--sudo-service-user` which exists", :aggregate_failures do
        expect_service_manager
        expect(Homebrew::Services::System).to receive(:root?).twice.and_return(true)
        expect(Homebrew::Services::System).to receive(:user_exists?).with("_serviced").and_return(true)
        expect { load_service(service, enable: true) }
          .to output("==> Successfully started `name` (label: service.name)\n").to_stdout
      end
    end

    context "with launchctl available" do
      let(:service) do
        service_to_load(
          service_file_generated?: false,
          source_service_file:     instance_double(Pathname, exist?: false),
          path_dirs:               [],
        )
      end

      it "triggers launchctl", :aggregate_failures do
        expect_service_manager(launchctl: true)
        expect(Homebrew::Services::System).to receive(:root?).twice.and_return(false)
        expect(described_class).to receive(:launchctl_load).once.and_return("service.name")
        expect { load_service(service) }.to output("==> Successfully ran `name` (label: service.name)\n").to_stdout
      end
    end

    context "with a compatible macOS source service file" do
      let(:service_file) { mktmpdir/"sh.brew.name.plist" }

      let(:source_service_file) { mktmpdir/"homebrew.mxcl.name.plist" }

      let(:service) do
        instance_double(
          Homebrew::Services::FormulaWrapper,
          name:                    "name",
          service_name:            "sh.brew.name",
          service_startup?:        false,
          service_file_generated?: false,
          service_file:,
          source_service_file:,
          path_dirs:               [],
        )
      end

      before do
        allow(Homebrew::Services::System).to receive_messages(launchctl?: true, root?: false, systemctl?: false)

        service_file

        source_service_file.write("service")
      end

      it "runs the service from its source", :aggregate_failures do
        expect(services_cli).to receive(:launchctl_load).with(service, file: source_service_file, enable: false)
                                                        .and_return("sh.brew.name")

        expect do
          services_cli.service_load(service, nil, enable: false)
        end.to output("==> Successfully ran `name` (label: sh.brew.name)\n").to_stdout
      end
    end

    context "with an unchanged generated macOS service" do
      let(:source_service_file) { mktmpdir/"sh.brew.name.plist" }

      let(:service) do
        instance_double(
          Homebrew::Services::FormulaWrapper,
          name:                    "name",
          service_name:            "sh.brew.name",
          service_startup?:        false,
          service_file_generated?: true,
          service_contents:        "generated service",
          source_service_file:,
          path_dirs:               [],
        )
      end

      let(:loaded_file) do
        loaded_file = mktmpdir/"not-loaded"
        allow(services_cli).to receive(:launchctl_load) do |_target, file:, **_options|
          loaded_file = Pathname(file)
          "sh.brew.name"
        end

        services_cli.service_load(service, nil, enable: false)
        loaded_file
      end

      before do
        allow(Homebrew::Services::System).to receive_messages(launchctl?: true, root?: false, systemctl?: false)

        source_service_file.write("generated service")
        service
      end

      it "runs the service from its source file" do
        expect(loaded_file).to eq(source_service_file)
      end
    end

    context "with user environment overrides" do
      let(:source_service_file) { write_test_file(mktmpdir/"sh.brew.name.plist", "source service") }

      let(:service) do
        instance_double(
          Homebrew::Services::FormulaWrapper,
          name:                    "name",
          service_name:            "sh.brew.name",
          service_startup?:        false,
          service_file_generated?: true,
          service_contents:        "generated service with overrides",
          source_service_file:,
          path_dirs:               [],
        )
      end

      let(:loaded_files) { [] }

      before do
        allow(Homebrew::Services::System).to receive_messages(launchctl?: true, root?: false, systemctl?: false)

        service

        allow(services_cli).to receive(:launchctl_load) do |_target, file:, **_options|
          loaded_files << [Pathname(file), Pathname(file).read]
          "sh.brew.name"
        end
      end

      it "runs a generated macOS service", :aggregate_failures do
        services_cli.service_load(service, nil, enable: false)
        loaded_file, contents = loaded_files.fetch(0)
        expect(contents).to eq(service.service_contents)
        expect([loaded_file.extname, loaded_file.exist?]).to eq([".plist", false])
      end
    end

    context "with missing service path directories" do
      let(:path_dirs) do
        [
          mktmpdir/"var/run",
          mktmpdir/"var/log",
        ]
      end

      let(:service) do
        instance_double(
          Homebrew::Services::FormulaWrapper,
          name:                    "name",
          service_name:            "service.name",
          service_startup?:        false,
          service_file_generated?: false,
          source_service_file:     instance_double(Pathname, exist?: false),
          path_dirs:,
        )
      end

      before do
        allow(Homebrew::Services::System).to receive_messages(launchctl?: true, root?: false)
        allow(described_class).to receive(:launchctl_load).and_return("service.name")
      end

      it "selects launchctl for a user service", :aggregate_failures do
        expect_service_manager(launchctl: true)
        expect(Homebrew::Services::System).to receive(:root?).twice.and_return(false)
        expect { services_cli.service_load(service, nil, enable: false) }
          .to output("==> Successfully ran `name` (label: service.name)\n").to_stdout
      end

      it "creates the directories before loading", :aggregate_failures do
        expect(described_class).to receive(:launchctl_load).once do
          expect(path_dirs).to all(be_a_directory)
          "service.name"
        end
        load_service(service)
      end
    end

    context "with systemctl available" do
      let(:service) do
        service_to_load(
          dest:      instance_double(Pathname, exist?: true),
          timed?:    false,
          path_dirs: [],
        )
      end

      it "triggers systemctl", :aggregate_failures do
        expect_service_manager(systemctl: true)
        expect(Homebrew::Services::System).to receive(:root?).twice.and_return(false)
        expect(Homebrew::Services::System::Systemctl).to receive(:run).once.and_return(true)
        expect { load_service(service) }.to output("==> Successfully ran `name` (label: service.name)\n").to_stdout
      end
    end

    context "with an enabled systemd service" do
      let(:service) do
        service_to_load(
          dest:      instance_double(Pathname, exist?: true),
          timed?:    false,
          path_dirs: [],
        )
      end

      it "represents correct action", :aggregate_failures do
        expect_service_manager(systemctl: true)
        expect(Homebrew::Services::System).to receive(:root?).twice.and_return(false)
        expect(Homebrew::Services::System::Systemctl).to receive(:run).twice.and_return(true)
        expect { load_service(service, enable: true) }
          .to output("==> Successfully started `name` (label: service.name)\n").to_stdout
      end
    end
  end
end
