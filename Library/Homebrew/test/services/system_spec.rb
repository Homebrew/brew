# typed: true
# frozen_string_literal: true

require "services/system"
require "test/support/helper/services"

RSpec.describe Homebrew::Services::System do
  include Test::Helper::Services

  let(:bindir) { mktmpdir }

  before { reset_services_memoization! }

  describe "#launchctl" do
    let(:launchctl) { bindir/"launchctl" }

    before do
      launchctl.write <<~SH
        #!/bin/sh
        exit 0
      SH
      launchctl.chmod 0755
    end

    it "returns the launchctl command location when available and nil when unavailable", :aggregate_failures do
      with_env(PATH: bindir.to_s) { expect(described_class.launchctl).to eq(launchctl) }

      reset_services_memoization!
      launchctl.unlink

      with_env(PATH: bindir.to_s) { expect(described_class.launchctl).to be_nil }
    end
  end

  describe "#launchctl?" do
    let(:launchctl) { bindir/"launchctl" }

    before do
      launchctl.write <<~SH
        #!/bin/sh
        exit 0
      SH
      launchctl.chmod 0755
    end

    it "returns true when launchctl is available and false when unavailable", :aggregate_failures do
      with_env(PATH: bindir.to_s) { expect(described_class.launchctl?).to be(true) }

      reset_services_memoization!
      launchctl.unlink

      with_env(PATH: bindir.to_s) { expect(described_class.launchctl?).to be(false) }
    end
  end

  describe "#systemctl?" do
    let(:systemctl) { bindir/"systemctl" }

    before do
      systemctl.write <<~SH
        #!/bin/sh
        exit 0
      SH
      systemctl.chmod 0755
    end

    it "returns true when systemctl is available and false when unavailable", :aggregate_failures do
      with_env(PATH: bindir.to_s) { expect(described_class.systemctl?).to be(true) }

      reset_services_memoization!
      systemctl.unlink

      with_env(PATH: bindir.to_s) { expect(described_class.systemctl?).to be(false) }
    end
  end

  describe "#root?" do
    it "checks if the command is ran as root" do
      expect(described_class.root?).to be(false)
    end
  end

  describe "#user" do
    it "returns the current username" do
      expect(described_class.user).to eq(ENV.fetch("USER"))
    end
  end

  describe "#user_exists?" do
    it "returns true when a specified user exists" do
      expect(described_class.user_exists?(ENV.fetch("USER"))).to be(true)
    end

    it "returns true when another user exists" do
      expect(described_class.user_exists?("root")).to be(true)
    end

    it "returns false when a specified user does not exist" do
      expect(described_class.user_exists?("not_a_real_user_#{SecureRandom.hex(4)}")).to be(false)
    end
  end

  describe "#domain_target" do
    it "returns the current domain target" do
      allow(described_class).to receive(:root?).and_return(false)
      expect(described_class.domain_target).to match(%r{gui/\d+})
    end

    it "returns the root domain target" do
      allow(described_class).to receive(:root?).and_return(true)
      expect(described_class.domain_target).to match("system")
    end

    context "when a new process runs outside the GUI session", :integration_test do
      let(:script) { TEST_FIXTURE_DIR/"scripts/services_domain_target.rb" }
      let(:env) do
        { "HOMEBREW_TEST_TMPDIR" => TEST_TMPDIR, "HOMEBREW_SERVICES_NO_DOMAIN_WARNING" => nil,
          "HOMEBREW_NO_ENV_HINTS" => nil }
      end

      it "uses the user domain and warns once when running through sudo" do
        stdout, stderr, status = ruby_script(
          script, env: env.merge("HOMEBREW_SUDO_USER" => "test", "HOMEBREW_SSH_TTY" => nil)
        )

        expect([stdout, stderr, status.success?]).to eq(["user/#{Process.uid}\n" * 2, <<~EOS, true])
          Warning: running through sudo, using user/* instead of gui/* domain.
          Hide this warning by setting `HOMEBREW_SERVICES_NO_DOMAIN_WARNING=1`.
          Hide these hints with `HOMEBREW_NO_ENV_HINTS=1` (see `man brew`).
        EOS
      end

      it "uses the user domain and warns once when running over SSH without owning the console" do
        stdout, stderr, status = ruby_script(
          script, "--other-console-owner",
          env: env.merge("HOMEBREW_SSH_TTY" => "/dev/ttys000", "HOMEBREW_SUDO_USER" => nil)
        )

        expect([stdout, stderr, status.success?]).to eq(["user/#{Process.uid}\n" * 2, <<~EOS, true])
          Warning: running over SSH without /dev/console ownership, using user/* instead of gui/* domain.
          Hide this warning by setting `HOMEBREW_SERVICES_NO_DOMAIN_WARNING=1`.
          Hide these hints with `HOMEBREW_NO_ENV_HINTS=1` (see `man brew`).
        EOS
      end
    end
  end

  describe "#candidate_domain_targets" do
    it "tries the user domain first when running through sudo" do
      ENV.delete("HOMEBREW_SSH_TTY")
      ENV["HOMEBREW_SUDO_USER"] = "test"
      ENV["HOMEBREW_SERVICES_NO_DOMAIN_WARNING"] = "1"
      allow(described_class).to receive(:root?).and_return(false)

      expect(described_class.candidate_domain_targets).to eq(["user/#{Process.uid}", "gui/#{Process.uid}"])
    end
  end

  describe "#boot_path" do
    it "macOS - returns the boot path" do
      allow(described_class).to receive(:launchctl?).and_return(true)
      expect(described_class.boot_path.to_s).to eq("/Library/LaunchDaemons")
    end

    it "SystemD - returns the boot path" do
      allow(described_class).to receive_messages(launchctl?: false, systemctl?: true)
      expect(described_class.boot_path.to_s).to eq("/usr/lib/systemd/system")
    end

    it "Unknown - raises an error" do
      allow(described_class).to receive_messages(launchctl?: false, systemctl?: false)
      expect do
        described_class.boot_path.to_s
      end.to raise_error(UsageError,
                         "Invalid usage: `brew services` is supported only on macOS or Linux (with systemd)!")
    end
  end

  describe "#user_path" do
    it "macOS - returns the user path" do
      ENV["HOME"] = "/tmp_home"
      allow(described_class).to receive_messages(launchctl?: true, systemctl?: false)
      expect(described_class.user_path.to_s).to eq("/tmp_home/Library/LaunchAgents")
    end

    it "systemD - returns the user path" do
      ENV["HOME"] = "/tmp_home"
      allow(described_class).to receive_messages(launchctl?: false, systemctl?: true)
      expect(described_class.user_path.to_s).to eq("/tmp_home/.config/systemd/user")
    end

    it "Unknown - raises an error" do
      ENV["HOME"] = "/tmp_home"
      allow(described_class).to receive_messages(launchctl?: false, systemctl?: false)
      expect do
        described_class.user_path.to_s
      end.to raise_error(UsageError,
                         "Invalid usage: `brew services` is supported only on macOS or Linux (with systemd)!")
    end
  end

  describe "#launchctl_find_service" do
    let(:label) { "homebrew.mxcl.foo" }

    it "returns failure when launchctl is not available" do
      allow(described_class).to receive(:launchctl).and_return(nil)
      _, success, type = described_class.launchctl_find_service(label)
      expect([success, type]).to match([be(false), :launchctl_list])
    end

    context "with launchctl available to a non-root user" do
      let(:launchctl) { bindir/"launchctl" }

      before do
        ENV.delete("HOMEBREW_SSH_TTY")
        ENV.delete("HOMEBREW_SUDO_USER")
        allow(described_class).to receive_messages(launchctl:, root?: false)
      end

      it "returns the service printed by the first domain that knows it" do
        launchctl.write <<~SH
          #!/bin/sh
          [ "$*" = "print user/#{Process.uid}/#{label}" ] && echo "state = running"
        SH
        launchctl.chmod 0755

        expect(described_class.launchctl_find_service(label)).to eq(["state = running", true, :launchctl_print])
      end

      it "falls back to listing a service that no domain knows" do
        launchctl.write <<~SH
          #!/bin/sh
          [ "$*" = "list #{label}" ] && echo '"PID" = 123;'
        SH
        launchctl.chmod 0755

        expect(described_class.launchctl_find_service(label)).to eq(['"PID" = 123;', true, :launchctl_list])
      end

      it "probes with sudo as root when asked", :aggregate_failures do
        expect(SystemCommand).to receive(:run)
          .with(launchctl.to_s, args: ["print", "gui/#{Process.uid}/#{label}"], sudo: true, sudo_as_root: true,
                                print_stderr: false)
          .and_return(instance_double(SystemCommand::Result, stdout: "state = running\n", success?: true))

        expect(described_class.launchctl_find_service(label, sudo: true))
          .to eq(["state = running", true, :launchctl_print])
      end
    end
  end

  describe "#launchctl_service_running?" do
    let(:label) { "homebrew.mxcl.foo" }

    it "delegates to launchctl_find_service" do
      allow(described_class).to receive(:launchctl_find_service)
        .with(label, sudo: false)
        .and_return(["output", true, :launchctl_print])
      expect(described_class.launchctl_service_running?(label)).to be true
    end
  end

  describe "#path" do
    it "macOS - user - returns the current relevant path" do
      ENV["HOME"] = "/tmp_home"
      allow(described_class).to receive_messages(root?: false, launchctl?: true, systemctl?: false)
      expect(described_class.path.to_s).to eq("/tmp_home/Library/LaunchAgents")
    end

    it "macOS - root- returns the current relevant path" do
      ENV["HOME"] = "/tmp_home"
      allow(described_class).to receive_messages(root?: true, launchctl?: true, systemctl?: false)
      expect(described_class.path.to_s).to eq("/Library/LaunchDaemons")
    end

    it "systemD - user - returns the current relevant path" do
      ENV["HOME"] = "/tmp_home"
      allow(described_class).to receive_messages(root?: false, launchctl?: false, systemctl?: true)
      expect(described_class.path.to_s).to eq("/tmp_home/.config/systemd/user")
    end

    it "systemD - root- returns the current relevant path" do
      ENV["HOME"] = "/tmp_home"
      allow(described_class).to receive_messages(root?: true, launchctl?: false, systemctl?: true)
      expect(described_class.path.to_s).to eq("/usr/lib/systemd/system")
    end
  end
end
