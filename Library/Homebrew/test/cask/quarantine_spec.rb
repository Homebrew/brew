# typed: true
# frozen_string_literal: true

RSpec.describe Cask::Quarantine do
  sig { returns(T.class_of(Cask::Quarantine)) }
  let(:klass) { described_class }

  it "identifies itself by name" do
    expect(klass.to_s).to eq("Cask::Quarantine")
  end

  context "when quarantine support is unavailable" do
    let(:file) { mktmpdir/"Test.app" }

    before do
      allow(klass).to receive_messages(available?: false, xattr: nil)
    end

    it "does not detect quarantine" do
      expect(klass.detect(file)).to be(false)
    end

    it "returns an empty quarantine status" do
      expect(klass.status(file)).to eq("")
    end

    it "does not release quarantine" do
      expect(klass).not_to receive(:system_command)

      klass.release!(download_path: file)
    end

    it "does not propagate quarantine" do
      expect(klass).not_to receive(:system_command!)

      klass.propagate(from: file, to: file)
    end

    it "does not inherit user approval" do
      expect(klass).not_to receive(:system_command)

      klass.inherit_user_approval!(download_path: file)
    end

    it "does not quarantine a cask" do
      expect(klass).not_to receive(:detect)

      klass.cask!(cask: instance_double(Cask::Cask), download_path: file)
    end

    it "does not copy extended attributes" do
      expect(file).not_to receive(:writable?)

      klass.copy_xattrs(file, file, command: class_double(SystemCommand))
    end
  end

  describe ".available?", :needs_macos do
    before do
      klass.remove_instance_variable(:@quarantine_support) if klass.instance_variable_defined?(:@quarantine_support)
    end

    it "uses FFI quarantine support when xattr works" do
      allow(klass).to receive(:xattr).and_return(Pathname("/usr/bin/xattr"))
      allow(klass).to receive(:system_command)
        .with(Pathname("/usr/bin/xattr"), args: ["-h"], print_stderr: false)
        .and_return(instance_double(SystemCommand::Result, success?: true))

      with_env(HOMEBREW_DEVELOPER: nil) do
        expect(klass.available?).to be(true)
      end
    end
  end

  describe ".cask!", :needs_macos do
    subject(:cask) do
      instance_double(
        Cask::Cask,
        url:      "https://example.com/download",
        homepage: "https://example.com",
      )
    end

    context "with a temporary download" do
      let(:download_path) { mktmpdir/"Test.dmg" }

      before do
        download_path.write("test")
        ENV.delete("HOMEBREW_DEVELOPER")
      end

      it "sets the quarantine attribute", :aggregate_failures do
        expect(klass.status(download_path)).to eq("")
        klass.cask!(cask:, download_path:)
        expect(klass.status(download_path))
          .to match(/\A[0-9a-f]{4};[0-9a-f]+;(?:Homebrew\\x20Cask)?;[0-9A-F-]{36}\z/i)
      end
    end

    context "when quarantine properties cannot be written" do
      let(:download_path) do
        tmpdir = mktmpdir
        tmpdir/"missing.dmg"
      end

      it "raises an error" do
        expect do
          with_env(HOMEBREW_DEVELOPER: nil) do
            klass.cask!(cask:, download_path:)
          end
        end.to raise_error(Cask::CaskQuarantineError, /Failed to set quarantine properties/)
      end
    end

    context "with macOS Launch Services available" do
      def download_path = Pathname("/tmp/Test.dmg")

      let(:quarantine_properties_key) { instance_double(Fiddle::Pointer) }

      let(:url) { instance_double(Fiddle::Pointer, null?: false) }

      let(:dictionary) { instance_double(Fiddle::Pointer, null?: false) }

      let(:properties) do
        path, agent_name, data_url, origin_url = Array.new(4) { instance_double(Fiddle::Pointer, null?: false) }
        {
          download_path.to_s             => path,
          "Homebrew Cask"                => agent_name,
          "https://example.com/download" => data_url,
          "https://example.com"          => origin_url,
        }.each do |string, pointer|
          allow(MacOS::FFI::CoreFoundation).to receive(:string_create).with(string).and_return(pointer)
        end
        allow(MacOS::FFI::CoreFoundation).to receive(:url_create_with_file_system_path).with(path).and_return(url)
        {
          MacOS::FFI::LaunchServices.quarantine_agent_name_key => agent_name,
          MacOS::FFI::LaunchServices.quarantine_type_key       => MacOS::FFI::LaunchServices.quarantine_type_web_download,
          MacOS::FFI::LaunchServices.quarantine_data_url_key   => data_url,
          MacOS::FFI::LaunchServices.quarantine_origin_url_key => origin_url,
        }
      end

      before do
        require "os/mac/ffi"
        allow(klass).to receive(:detect).with(download_path).and_return(false)
        allow(MacOS::FFI::CoreFoundation).to receive_messages(
          release: nil, url_quarantine_properties_key: quarantine_properties_key,
        )
        allow(MacOS::FFI::LaunchServices).to receive_messages(
          quarantine_agent_name_key:    instance_double(Fiddle::Pointer),
          quarantine_type_key:          instance_double(Fiddle::Pointer),
          quarantine_type_web_download: instance_double(Fiddle::Pointer),
          quarantine_data_url_key:      instance_double(Fiddle::Pointer),
          quarantine_origin_url_key:    instance_double(Fiddle::Pointer),
        )

        ENV.delete("HOMEBREW_DEVELOPER")
      end

      it "uses FFI quarantining by default", :aggregate_failures do
        expect(MacOS::FFI::CoreFoundation).to receive(:dictionary_create).with(properties).and_return(dictionary)
        expect(MacOS::FFI::CoreFoundation).to receive(:url_set_resource_property_for_key)
          .with(url, quarantine_properties_key, dictionary)
          .and_return(true)
        klass.cask!(cask:, download_path:)
      end
    end
  end

  describe ".propagate" do
    let(:source) { mktmpdir/"download.zip" }
    let(:destination) { mktmpdir }

    before do
      allow(klass).to receive(:available?).and_return(true)
    end

    it "does nothing when the source is not quarantined" do
      allow(klass).to receive(:status).with(source).and_return("")
      expect(klass).not_to receive(:system_command!)

      klass.propagate(from: source, to: destination)
    end

    it "reads the source metadata once when propagating quarantine" do
      allow(klass).to receive(:system_command!)
      allow(klass).to receive_messages(
        xattr:          Pathname("/usr/bin/xattr"),
        system_command: instance_double(SystemCommand::Result, success?: true),
      )
      expect(klass).to receive(:status).with(source).once.and_return("0083;6723b9fa;Safari;event-id")

      klass.propagate(from: source, to: destination)
    end

    it "raises when the quarantine attribute cannot be written", :needs_macos do
      allow(klass).to receive(:status).with(source).and_return("0083;6723b9fa;Safari;event-id")
      allow(klass).to receive(:system_command!)
      allow(klass).to receive(:system_command)
        .and_return(instance_double(SystemCommand::Result, success?: false, stderr: "xattr: Permission denied\n"))

      expect { klass.propagate(from: source, to: destination) }.to raise_error(
        Cask::CaskQuarantinePropagationError,
        /Failed to quarantine one or more files within #{destination}\..*xattr: Permission denied/m,
      )
    end
  end

  describe ".release!", :needs_macos do
    let(:download_path) { mktmpdir/"Test.dmg" }

    before do
      download_path.write("test")
      cask = instance_double(Cask::Cask, url: "https://example.com/download", homepage: "https://example.com")
      klass.cask!(cask:, download_path:)
    end

    it "removes the quarantine attribute" do
      expect { klass.release!(download_path:) }.to change { klass.detect(download_path) }.from(true).to(false)
    end

    it "raises when the quarantine attribute cannot be removed" do
      removal_args = ["-d", Cask::Quarantine::QUARANTINE_ATTRIBUTE, download_path]
      allow(klass).to receive(:system_command).and_call_original
      allow(klass).to receive(:system_command)
        .with(an_instance_of(Pathname), args: removal_args, print_stderr: false)
        .and_return(instance_double(SystemCommand::Result, success?: false, stderr: "xattr: Permission denied\n"))

      expect { klass.release!(download_path:) }.to raise_error(
        Cask::CaskQuarantineReleaseError,
        /Failed to release #{download_path} from quarantine\..*xattr: Permission denied/m,
      )
    end
  end

  describe ".app_management_permissions_granted?" do
    let(:app) { mktmpdir/"Test.app" }
    let(:command) { class_double(SystemCommand) }
    let(:test_file) { app/".homebrew-write-test" }

    before { app.mkpath }

    context "when the app belongs to another user and group" do
      before { allow(app).to receive_messages(owned?: false, grpowned?: false) }

      it "writes the probe directly if the app is world-writable", :aggregate_failures do
        app.chmod(0777)
        expect(command).not_to receive(:run!)

        expect(klass.app_management_permissions_granted?(app:, command:)).to be(true)
        expect(app.children).to be_empty
      end

      it "writes the probe with elevated permissions if needed otherwise", :aggregate_failures do
        app.chmod(0755)
        expect(command).to receive(:run!).with("touch", args: [test_file], print_stderr: false, sudo: nil).ordered
        expect(command).to receive(:run!).with("rm", args: [test_file], print_stderr: false, sudo: nil).ordered

        expect(klass.app_management_permissions_granted?(app:, command:)).to be(true)
      end
    end

    it "warns instead of relying on the system prompt when that is disabled", :aggregate_failures do
      ENV["HOMEBREW_NO_APP_MANAGEMENT_PERMISSIONS_PROMPT"] = "1"
      allow(File).to receive(:write).with(test_file, "").and_raise(Errno::EPERM)
      granted = []

      expect { granted << klass.app_management_permissions_granted?(app:, command:) }
        .to output(/Your terminal does not have App Management permissions/).to_stderr
      expect(granted).to eq([false])
    end
  end

  describe ".copy_xattrs", :needs_macos do
    context "when the destination is writable" do
      let(:source) { Pathname("/tmp/Source.app") }

      before { require "os/mac/ffi" }

      it "uses FFI" do
        destination = Pathname("/tmp/Destination.app")
        command = class_double(SystemCommand)

        allow(destination).to receive(:writable?).and_return(true)
        expect(MacOS::FFI).to receive(:copy_xattrs).with(source.to_s, destination.to_s)

        with_env(HOMEBREW_DEVELOPER: nil) { klass.copy_xattrs(source, destination, command:) }
      end
    end

    context "with an isolated environment and optional elevation" do
      let(:source) { Pathname("/tmp/Source.app") }

      let(:destination) { Pathname("/tmp/Destination.app") }

      let(:command) { class_double(SystemCommand) }

      before do
        require "os/mac/ffi"

        command
        allow(destination).to receive(:writable?).and_return(false)
      end

      it "starts the helper" do
        expect(command).to receive(:run!).with(
          "/usr/bin/env",
          args: [
            "-i", "HOMEBREW_BUNDLER_VERSION=#{HOMEBREW_BUNDLER_VERSION}", *HOMEBREW_RUBY_EXEC_ARGS,
            OS::Mac::Cask::Quarantine::COPY_XATTRS_SCRIPT,
            source,
            destination
          ],
          sudo: nil,
        )

        with_env(HOMEBREW_DEVELOPER: nil) { klass.copy_xattrs(source, destination, command:) }
      end
    end

    context "without an inherited Bundler version" do
      let(:tmpdir) { mktmpdir }

      let(:destination) { tmpdir/"destination" }

      before do
        require "os/mac/ffi"

        source = tmpdir/"source"
        destination
        source.write("source")
        destination.write("destination")
        MacOS::FFI.set_xattr(source.to_s, "com.homebrew.test.source", "source")

        allow(destination).to receive(:writable?).and_return(false)
        ENV.delete("HOMEBREW_BUNDLER_VERSION")
        ENV["HOMEBREW_NO_SUDO"] = "1"
        klass.copy_xattrs(source, destination, command: SystemCommand)
      end

      it "copies extended attributes", :needs_mac_tools do
        expect(MacOS::FFI.get_xattr(destination.to_s, "com.homebrew.test.source")).to eq("source")
      end
    end
  end

  describe ".user_approved?" do
    let(:file) { Pathname("/tmp/Test.app") }

    before do
      allow(klass).to receive(:xattr).and_return(Pathname("/usr/bin/xattr"))
    end

    it "does not locate xattr when quarantine is unavailable" do
      allow(klass).to receive(:available?).and_return(false)
      expect(klass).not_to receive(:xattr)

      klass.user_approved?(file)
    end

    it "returns true when the user approval flag is set" do
      allow(klass).to receive(:status).with(file).and_return("01c3;6723b9fa;Safari;event-id")

      expect(klass.user_approved?(file)).to be(true)
    end

    it "returns false when the user approval flag is not set" do
      allow(klass).to receive(:status).with(file).and_return("0183;6723b9fa;Safari;event-id")

      expect(klass.user_approved?(file)).to be(false)
    end
  end

  describe ".inherit_user_approval!" do
    def file = Pathname("/tmp/Test.app")
    let(:xattr) { Pathname("/usr/bin/xattr") }

    context "with existing quarantine metadata" do
      before do
        allow(klass)
          .to receive_messages(detect: true, status: "0381;6a51855d;;3C86362A-29CA-4D55-90E7-A6621B9CC78D", xattr:)
      end

      it "sets the user approval flag and preserves the metadata" do
        expect(klass).to receive(:system_command).with(
          "/usr/bin/xargs",
          args:         [
            "-0",
            "--",
            xattr,
            "-w",
            Cask::Quarantine::QUARANTINE_ATTRIBUTE,
            "03c1;6a51855d;;3C86362A-29CA-4D55-90E7-A6621B9CC78D",
          ],
          input:        file.to_s,
          print_stderr: false,
        ).and_return(instance_double(SystemCommand::Result, success?: true))

        klass.inherit_user_approval!(download_path: file)
      end

      it "raises when the approval cannot be recorded" do
        allow(klass).to receive(:system_command)
          .and_return(instance_double(SystemCommand::Result, success?: false, stderr: "xattr: Permission denied\n"))

        expect { klass.inherit_user_approval!(download_path: file) }.to raise_error(
          Cask::CaskQuarantineReleaseError,
          /Failed to release #{file} from quarantine\..*xattr: Permission denied/m,
        )
      end
    end

    context "for nested helpers only within the literal app path" do
      let(:tmpdir) { mktmpdir }

      let(:app) { tmpdir/"Test?.app" }

      let(:helper) { app/"Contents/Resources/Copied Helper.app" }

      before do
        (helper/"Contents/MacOS").mkpath
        FileUtils.touch helper/"Contents/MacOS/Helper"
        (helper/"external").make_symlink(tmpdir)
        (tmpdir/"TestX.app/Contents").mkpath

        allow(klass)
          .to receive_messages(detect: true, status: "0381;6a51855d;;3C86362A-29CA-4D55-90E7-A6621B9CC78D", xattr:)
      end

      it "inherits approval" do
        expect(klass).to receive(:system_command).with(
          "/usr/bin/xargs",
          args:         [
            "-0",
            "--",
            xattr,
            "-w",
            Cask::Quarantine::QUARANTINE_ATTRIBUTE,
            "03c1;6a51855d;;3C86362A-29CA-4D55-90E7-A6621B9CC78D",
          ],
          input:        [
            app,
            app/"Contents",
            app/"Contents/Resources",
            helper,
            helper/"Contents",
            helper/"Contents/MacOS",
            helper/"Contents/MacOS/Helper",
          ].join("\0"),
          print_stderr: false,
        ).and_return(instance_double(SystemCommand::Result, success?: true))

        klass.inherit_user_approval!(download_path: app)
      end
    end
  end

  describe ".signing_identity", :needs_macos do
    let(:file) { Pathname("/tmp/Test.app") }
    let(:requirement) do
      'identifier "sh.brew.test-app" and anchor apple generic and certificate leaf[subject.OU] = "ABCDE12345"'
    end

    it "returns the validated designated requirement without invoking codesign", :aggregate_failures do
      allow(MacOS::FFI::Security).to receive(:designated_requirement).with(file.to_s).and_return(requirement)
      expect(klass).not_to receive(:system_command)

      expect(klass.signing_identity(file)).to have_attributes(requirement:)
    end

    it "returns nil when the signature cannot be verified" do
      allow(MacOS::FFI::Security).to receive(:designated_requirement).with(file.to_s).and_return(nil)

      expect(klass.signing_identity(file)).to be_nil
    end
  end

  describe ".signing_identity_match" do
    it "does not match an app that does not exist", :every_os do
      identity = Cask::Quarantine::SigningIdentity.new(requirement: 'identifier "sh.brew.test-app" and anchor apple')

      expect(klass.signing_identity_match(mktmpdir/"Missing.app", identity)).to be_nil
    end
  end

  describe ".signing_identity_match", :needs_macos do
    let(:file) { Pathname("/tmp/Test.app") }
    let(:requirement) { 'identifier "sh.brew.test-app" and anchor apple' }
    let(:identity) { Cask::Quarantine::SigningIdentity.new(requirement:) }

    it "checks the new app against the previous version's designated requirement", :aggregate_failures do
      expect(MacOS::FFI::Security).to receive(:requirement_match).with(file.to_s, requirement).and_return(true)

      expect(klass.signing_identity_match(file, identity)).to be(true)
    end
  end
end
