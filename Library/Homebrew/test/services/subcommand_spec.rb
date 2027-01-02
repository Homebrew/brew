# typed: strict
# frozen_string_literal: true

require "cmd/services"

RSpec.describe Homebrew::Cmd::Services do
  sig { params(launchctl: T::Boolean, systemctl: T::Boolean, root: T::Boolean).void }
  def stub_service_manager(launchctl: true, systemctl: false, root: false)
    allow(Homebrew::Services::System).to receive_messages(launchctl?: launchctl, systemctl?: systemctl, root?: root)
  end

  sig { params(argv: String).void }
  def run_services(*argv)
    described_class.new(argv).run
  end

  sig { returns(RSpec::Mocks::ArgumentMatchers::ArrayIncludingMatcher) }
  def testball_targets
    stub_formula_loader(formula("testball", url: "https://brew.sh/testball-1.0.tar.gz"))
    array_including(an_object_having_attributes(class: Homebrew::Services::FormulaWrapper, name: "testball"))
  end

  before do
    ENV.delete("HOMEBREW_TMUX")
    stub_service_manager
  end

  describe "#run" do
    it "refuses to run under tmux when the pasteboard is unreachable" do
      ENV["HOMEBREW_TMUX"] = "1"
      allow(File).to receive(:exist?).and_call_original
      allow(File).to receive(:exist?).with("/usr/bin/pbpaste").and_return(true)
      allow(SystemCommand).to receive(:quiet_system).with("/usr/bin/pbpaste").and_return(false)

      expect { run_services("list") }
        .to raise_error(UsageError, /`brew services` does not work under tmux\. Run it outside this session\./)
    end

    it "requires launchctl or systemctl" do
      stub_service_manager(launchctl: false, systemctl: false)

      expect { run_services("list") }
        .to raise_error(UsageError, /`brew services` is supported only on macOS or Linux \(with systemd\)!/)
    end

    it "passes the session bus environment through to systemctl", :aggregate_failures do
      stub_service_manager(launchctl: false, systemctl: true)
      allow(Homebrew::Services::Formulae).to receive(:services_list).and_return([])
      ENV["HOMEBREW_DBUS_SESSION_BUS_ADDRESS"] = "unix:path=/run/user/1000/bus"
      ENV["HOMEBREW_XDG_RUNTIME_DIR"] = "/run/user/1000"

      run_services("list")

      expect(ENV.fetch("DBUS_SESSION_BUS_ADDRESS")).to eq("unix:path=/run/user/1000/bus")
      expect(ENV.fetch("XDG_RUNTIME_DIR")).to eq("/run/user/1000")
    end

    context "with `--sudo-service-user`" do
      it "requires root privileges" do
        expect { run_services("start", "testball", "--sudo-service-user=_serviced") }
          .to raise_error(UsageError, /`--sudo-service-user` requires root privileges\./)
      end

      it "is only available with launchctl" do
        stub_service_manager(launchctl: false, systemctl: true, root: true)

        expect { run_services("start", "testball", "--sudo-service-user=_serviced") }
          .to raise_error(UsageError, /`--sudo-service-user` is available only on macOS\./)
      end

      it "sets the user that root services run as", :aggregate_failures do
        stub_service_manager(root: true)
        allow(Homebrew::Services::Formulae).to receive(:available_services).and_return([])

        expect(Homebrew::Services::Cli).to receive(:sudo_service_user=).with("_serviced")
        run_services("start", "--all", "--sudo-service-user=_serviced")
      end
    end

    context "with a named formula" do
      it "kills its service" do
        expect(Homebrew::Services::Cli).to receive(:kill).with(testball_targets, verbose: false)
        run_services("kill", "testball")
      end

      it "runs its service" do
        expect(Homebrew::Services::Cli).to receive(:run).with(testball_targets, nil, verbose: false)
        run_services("run", "testball")
      end

      it "starts its service from the given service file" do
        expect(Homebrew::Services::Cli).to receive(:start).with(testball_targets, "/custom.plist", verbose: false)
        run_services("start", "testball", "--file=/custom.plist")
      end

      it "stops its service, waiting up to a minute by default" do
        expect(Homebrew::Services::Cli).to receive(:stop)
          .with(testball_targets, verbose: false, no_wait: false, max_wait: 60.0, keep: false)
        run_services("stop", "testball")
      end

      it "stops its service with the given wait and keeps it registered" do
        expect(Homebrew::Services::Cli).to receive(:stop)
          .with(testball_targets, verbose: false, no_wait: false, max_wait: 5.0, keep: true)
        run_services("stop", "testball", "--max-wait=5", "--keep")
      end
    end

    context "with `--all`" do
      sig { returns(T::Array[Homebrew::Services::FormulaWrapper]) }
      def all_services = [instance_double(Homebrew::Services::FormulaWrapper, name: "testball")]

      it "starts the unloaded services the user may manage", :aggregate_failures do
        services = all_services
        expect(Homebrew::Services::Formulae).to receive(:available_services).with(loaded: false, skip_root: true)
                                                                            .and_return(services)
        expect(Homebrew::Services::Cli).to receive(:start).with(services, nil, verbose: false)
        run_services("start", "--all")
      end

      it "stops the loaded services, including root services when run as root", :aggregate_failures do
        stub_service_manager(root: true)
        services = all_services
        expect(Homebrew::Services::Formulae).to receive(:available_services).with(loaded: true, skip_root: false)
                                                                            .and_return(services)
        expect(Homebrew::Services::Cli).to receive(:stop)
          .with(services, verbose: false, no_wait: false, max_wait: 60.0, keep: false)
        run_services("stop", "--all")
      end

      it "kills every available service", :aggregate_failures do
        services = all_services
        expect(Homebrew::Services::Formulae).to receive(:available_services).with(no_args).and_return(services)
        expect(Homebrew::Services::Cli).to receive(:kill).with(services, verbose: false)
        run_services("kill", "--all")
      end
    end

    it "rejects a listed service with an unknown status" do
      services = [{ name: "testball", status: :bogus }]
      allow(Homebrew::Services::Formulae).to receive(:services_list).and_return(services)

      expect { run_services("list") }.to raise_error(ArgumentError, "Unknown service status: :bogus")
    end
  end

  describe Homebrew::Cmd::Services::InfoSubcommand do
    describe "::pretty_bool" do
      it "shows a tick or a cross on a terminal that allows emoji", :aggregate_failures do
        ENV.delete("HOMEBREW_NO_EMOJI")
        allow($stdout).to receive(:tty?).and_return(true)

        expect(Tty.strip_ansi(described_class.pretty_bool(true))).to eq("✔")
        expect(Tty.strip_ansi(described_class.pretty_bool(false))).to eq("✘")
      end
    end
  end
end
