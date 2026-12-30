# typed: true
# frozen_string_literal: true

RSpec.describe Cask::Artifact::Pkg, :cask do
  subject(:fake_system_command) { class_double(SystemCommand) }

  let(:cask) { Cask::CaskLoader.from_path(cask_path("with-installable")) }

  before do
    InstallHelper.install_without_artifacts(cask)
  end

  describe ".from_args" do
    it "deprecates allow_untrusted" do
      expect { described_class.from_args(cask, "MyFancyPkg/Fancy.pkg", allow_untrusted: true) }
        .to raise_error(MethodDeprecatedError, /allow_untrusted/)
    end
  end

  describe "install_phase" do
    it "runs the system installer on the specified pkgs" do
      pkg = cask.artifacts.find { |a| a.is_a?(described_class) }

      current_user = User.current&.to_s
      expect(fake_system_command).to receive(:run!).with(
        "/usr/sbin/installer",
        args:         ["-pkg", cask.staged_path.join("MyFancyPkg", "Fancy.pkg"), "-target", "/"],
        sudo:         true,
        sudo_as_root: true,
        print_stdout: true,
        env:          {
          "LOGNAME"  => an_instance_of(String).and(eq(current_user)),
          "USER"     => an_instance_of(String).and(eq(current_user)),
          "USERNAME" => an_instance_of(String).and(eq(current_user)),
        },
      )

      pkg.install_phase(command: fake_system_command)
    end

    it "does not pass allowUntrusted when the option is explicitly false" do
      pkg = described_class.new(cask, "MyFancyPkg/Fancy.pkg", allow_untrusted: false)

      expect(fake_system_command).to receive(:run!).with(
        "/usr/sbin/installer",
        args:         ["-pkg", cask.staged_path.join("MyFancyPkg", "Fancy.pkg"), "-target", "/"],
        sudo:         true,
        sudo_as_root: true,
        print_stdout: true,
        env:          {
          "LOGNAME"  => an_instance_of(String).and(eq(User.current&.to_s)),
          "USER"     => an_instance_of(String).and(eq(User.current&.to_s)),
          "USERNAME" => an_instance_of(String).and(eq(User.current&.to_s)),
        },
      )

      pkg.install_phase(command: fake_system_command)
    end

    it "names the packages it found when the pkg is missing" do
      pkg = described_class.new(cask, "MyFancyPkg/Missing.pkg")

      expect { pkg.install_phase(command: fake_system_command) }.to raise_error(
        Cask::CaskError,
        "Could not find PKG source file 'MyFancyPkg/Missing.pkg', found 'MyFancyPkg/Fancy.pkg' instead.",
      )
    end

    it "reports only the missing pkg when the cask has no packages" do
      FileUtils.rm_r cask.staged_path/"MyFancyPkg/Fancy.pkg"
      pkg = described_class.new(cask, "MyFancyPkg/Missing.pkg")

      expect { pkg.install_phase(command: fake_system_command) }
        .to raise_error(Cask::CaskError, "Could not find PKG source file 'MyFancyPkg/Missing.pkg'.")
    end
  end

  describe "choices" do
    let(:cask) { Cask::CaskLoader.from_path(cask_path("with-choices")) }

    let(:pkg) { cask.artifacts.find { |a| a.is_a?(described_class) } }

    let(:file) { instance_double(Tempfile, path: Pathname.new("/tmp/choices.xml")) }

    let(:current_user) { User.current&.to_s }

    let(:install_options) do
      {
        args:         [
          "-pkg", cask.staged_path.join("MyFancyPkg", "Fancy.pkg"),
          "-target", "/", "-applyChoiceChangesXML",
          cask.staged_path.join("/tmp/choices.xml")
        ],
        sudo:         true,
        sudo_as_root: true,
        print_stdout: true,
        env:          {
          "LOGNAME"  => an_instance_of(String).and(eq(current_user)),
          "USER"     => an_instance_of(String).and(eq(current_user)),
          "USERNAME" => an_instance_of(String).and(eq(current_user)),
        },
      }
    end

    before do
      allow(Tempfile).to receive(:open).and_yield(file)
      allow(file).to receive_messages(write: nil, close: nil, unlink: nil)
      allow(fake_system_command).to receive(:run!)
    end

    it "writes the choice changes XML to a temporary file", :aggregate_failures do
      expect(file).to receive(:write).with <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <array>
        \t<dict>
        \t\t<key>attributeSetting</key>
        \t\t<integer>1</integer>
        \t\t<key>choiceAttribute</key>
        \t\t<string>selected</string>
        \t\t<key>choiceIdentifier</key>
        \t\t<string>choice1</string>
        \t</dict>
        </array>
        </plist>
      XML
      expect(file).to receive(:close)
      expect(file).to receive(:unlink)
      expect(Tempfile).to receive(:open).and_yield(file)
      pkg.install_phase(command: fake_system_command)
    end

    it "passes the choice changes XML to the system installer" do
      expect(fake_system_command).to receive(:run!).with("/usr/sbin/installer", **install_options)
      pkg.install_phase(command: fake_system_command)
    end
  end
end
