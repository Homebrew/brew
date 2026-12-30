# typed: true
# frozen_string_literal: true

require_relative "shared_examples"

RSpec.describe UnpackStrategy::Dmg do
  def command_result(**attributes) = instance_double(SystemCommand::Result, **attributes)

  describe UnpackStrategy::Dmg::Bom, :needs_macos do
    it "ignores Desktop DB at the volume root" do
      expect(described_class.dmg_metadata?(Pathname("./Desktop DB"))).to be true
    end

    it "ignores Desktop DF at the volume root" do
      expect(described_class.dmg_metadata?(Pathname("./Desktop DF"))).to be true
    end

    it "preserves Desktop DB inside an application" do
      expect(described_class.dmg_metadata?(Pathname("Example.app/Contents/Resources/Desktop DB"))).to be false
    end

    it "preserves Desktop DF inside an application" do
      expect(described_class.dmg_metadata?(Pathname("Example.app/Contents/Resources/Desktop DF"))).to be false
    end

    describe "::bom" do
      let(:volume) { mktmpdir }

      def find_result(**attributes) = command_result(command: ["find", ".", "-print0"], stderr: "", **attributes)

      def interrupted_find = find_result(stderr: "find: .: Interrupted system call\n")

      it "lists a volume's contents without disk image metadata or symlinks to system directories" do
        (volume/"Example.app/Contents").mkpath
        (volume/".background").mkpath
        FileUtils.touch [volume/"Example.app/Contents/Info.plist", volume/".background/image.png", volume/".DS_Store"]
        FileUtils.ln_s "/Applications", volume/"Applications"

        expect(described_class.bom(volume).lines(chomp: true))
          .to contain_exactly(".", "./Example.app", "./Example.app/Contents", "./Example.app/Contents/Info.plist")
      end

      it "retries when listing the volume is interrupted", :aggregate_failures do
        expect(SystemCommand).to receive(:run)
          .with("find", hash_including(chdir: volume))
          .and_return(interrupted_find, find_result(stdout: ".\0./Example.app\0"))

        expect(described_class.bom(volume)).to eq(".\n./Example.app")
      end

      it "gives up when listing the volume is interrupted three times", :aggregate_failures do
        expect(SystemCommand).to receive(:run).exactly(3).times.and_return(interrupted_find)

        expect { described_class.bom(volume) }
          .to raise_error(RuntimeError, "Command `find . -print0` was interrupted.")
      end

      it "raises an error when the volume has no contents" do
        allow(SystemCommand).to receive(:run).and_return(find_result(stdout: ""))

        expect { described_class.bom(volume) }
          .to raise_error(UnpackStrategy::Dmg::Bom::EmptyError, "BOM for path '#{volume}' is empty.")
      end
    end
  end

  describe UnpackStrategy::Dmg::Mount do
    subject(:mount) { described_class.new(volume) }

    let(:volume) { mktmpdir }

    def diskutil(*args) = receive(:run).with("diskutil", hash_including(args:))

    describe "#eject" do
      def command_error = ErrorDuringExecution.new(["diskutil"], status: 1)

      it "runs no commands when the volume is no longer mounted" do
        volume.rmdir

        expect(SystemCommand).not_to receive(:run)

        mount.eject
      end

      it "forces the volume to unmount after failing to eject it twice", :aggregate_failures do
        allow(mount).to receive(:sleep)
        allow(mount.path).to receive(:mountpoint?).and_return(true)

        expect(SystemCommand).to diskutil("info", "-plist", mount.path).twice.and_raise(command_error)
        expect(SystemCommand).to diskutil("unmount", "force", mount.path).and_return(command_result)

        mount.eject
      end

      it "raises the error when forcing the volume to unmount fails too" do
        allow(mount).to receive(:sleep)
        allow(mount.path).to receive(:mountpoint?).and_return(true)
        error = command_error
        allow(SystemCommand).to receive(:run).and_raise(error)

        expect { mount.eject }.to raise_error(error)
      end
    end

    describe "#extract" do
      let(:unpack_dir) { mktmpdir }

      def empty_bom = UnpackStrategy::Dmg::Bom::EmptyError.new(volume)

      def ditto
        receive(:run).with("ditto", hash_including(args: ["--bom", kind_of(String), "--", mount.path, unpack_dir]))
      end

      it "copies the volume's contents without disk image metadata and makes them writable",
         :aggregate_failures, :needs_macos do
        (volume/"Example.app").mkpath
        (volume/"Example.app/Info.plist").write("info")
        (volume/"Example.app/Info.plist").chmod 0444
        FileUtils.touch volume/".DS_Store"

        mount.extract(to: unpack_dir)

        expect(unpack_dir/"Example.app/Info.plist").to be_writable
        expect(unpack_dir/".DS_Store").not_to exist
      end

      it "copies only the contents listed for the volume", :aggregate_failures do
        allow(UnpackStrategy::Dmg::Bom).to receive(:bom).with(mount.path).and_return(".\n./Example.app")
        listed_contents = []
        expect(SystemCommand).to receive(:run).with("mkbom", any_args).ordered do |_, args:, **|
          listed_contents << Pathname(args.fetch(2)).read
          command_result
        end
        expect(SystemCommand).to ditto.ordered.and_return(command_result)

        mount.extract(to: unpack_dir)

        expect(listed_contents).to eq([".\n./Example.app\n"])
      end

      it "lists the volume's contents again when none were listed", :aggregate_failures do
        allow(mount).to receive(:sleep)
        allow(SystemCommand).to receive(:run).with("mkbom", any_args).and_return(command_result)

        expect(UnpackStrategy::Dmg::Bom).to receive(:bom).twice.and_invoke(->(_) { raise empty_bom }, ->(_) { "." })
        expect(SystemCommand).to ditto.and_return(command_result)

        mount.extract(to: unpack_dir)
      end

      it "raises the error when the volume lists no contents three times", :aggregate_failures do
        allow(mount).to receive(:sleep)
        error = empty_bom
        expect(UnpackStrategy::Dmg::Bom).to receive(:bom).exactly(3).times.and_raise(error)
        expect(SystemCommand).not_to receive(:run)

        expect { mount.extract(to: unpack_dir) }.to raise_error(error)
      end
    end
  end

  describe UnpackStrategy::Dmg::Mount, :needs_macos do
    subject(:mount) { described_class.new(path) }

    let(:path) { mktmpdir }
    let(:plist) { { "DeviceNode" => "/dev/disk4s1" } }

    before do
      disk_info = instance_double(SystemCommand::Result, plist:)
      allow(mount).to receive(:system_command!)
        .with("diskutil", hash_including(args: ["info", "-plist", path]))
        .and_return(disk_info)
      allow(mount).to receive(:sleep)
    end

    it "unmounts the volume before ejecting its device", :aggregate_failures do
      expect(mount).to receive(:system_command).with("umount", hash_including(args: [path])).ordered
      expect(mount).to receive(:system_command!)
        .with("diskutil", hash_including(args: ["eject", "/dev/disk4s1"]))
        .ordered

      mount.eject
    end

    it "retries ejecting the same device once the volume is unmounted", :aggregate_failures do
      error = ErrorDuringExecution.new(["diskutil", "eject"], status: 1)
      allow(mount).to receive(:system_command)
      expect(mount).to receive(:system_command!)
        .with("diskutil", hash_including(args: ["eject", "/dev/disk4s1"]))
        .twice
        .and_raise(error)

      expect { mount.eject }.not_to raise_error
    end

    context "with an APFS volume" do
      let(:plist) do
        { "DeviceNode" => "/dev/disk5s1", "APFSPhysicalStores" => [{ "APFSPhysicalStore" => "disk4s1" }] }
      end

      it "ejects the physical store" do
        allow(mount).to receive(:system_command)
        expect(mount).to receive(:system_command!)
          .with("diskutil", hash_including(args: ["eject", "disk4s1"]))

        mount.eject
      end
    end
  end

  describe "#mount", :needs_macos do
    subject(:path) { TEST_FIXTURE_DIR/"cask/container.dmg" }

    include_examples "UnpackStrategy::detect"

    describe "archive extraction" do
      let(:dir) { mktmpdir.to_s }

      let(:unpack_dir) { Pathname(dir) }

      before do
        allow(Sandbox).to receive(:isolate_operation?).and_return(true)
        allow(Sandbox).to receive(:operation)

        mount = instance_double(UnpackStrategy::Dmg::Mount)
        unpack_strategy = described_class.new(path)

        allow(unpack_strategy).to receive(:mount).with(verbose: false).and_yield([mount])
        allow(mount).to receive(:extract).with(to: unpack_dir, verbose: false) do
          (unpack_dir/"container").mkpath
        end

        unpack_strategy.extract(to: unpack_dir)
      end

      specify "#extract" do
        expect(unpack_dir.children(false).map(&:to_s)).to contain_exactly("container")
      end
    end

    context "with an unrelated attach failure" do
      let(:unpack_strategy) { described_class.new(path) }

      let(:attach_result) { instance_double(SystemCommand::Result, success?: false, stdout: "") }

      before do
        allow(described_class).to receive(:diskutil_image?).and_return(false)
        unpack_strategy
        attach_result
      end

      it "does not treat the failure as a licence agreement", :aggregate_failures do
        attach_error = ErrorDuringExecution.new(["hdiutil", "attach"], status: 1)

        allow(unpack_strategy).to receive(:system_command).and_return(attach_result)
        expect(attach_result).to receive(:assert_success!).and_raise(attach_error)
        expect(unpack_strategy).not_to receive(:system_command!)

        expect { unpack_strategy.mount { nil } }.to raise_error(attach_error)
      end
    end
  end

  describe "#mount when hdiutil cancels attachment of a problematic disk image", :needs_macos do
    subject(:path) { TEST_FIXTURE_DIR/"cask/container.dmg" }

    let(:unpack_strategy) { described_class.new(path) }
    let(:stderr) do
      <<~EOS
        There may be a problem with this disk image. Are you sure you want to open it?
        hdiutil: WARNING: 'hdiutil attach -nobrowse -readonly ...' is deprecated.
        hdiutil: attach canceled
      EOS
    end
    let(:attach_error) do
      ErrorDuringExecution.new(["hdiutil", "attach", path], status: 1, output: [[:stderr, stderr]])
    end

    before do
      allow(described_class).to receive(:diskutil_image?).and_return(false)
      attach_result = instance_double(SystemCommand::Result, success?: false, stdout: "")
      allow(unpack_strategy).to receive(:system_command).and_return(attach_result)
      allow(attach_result).to receive(:assert_success!).and_raise(attach_error)
      allow(unpack_strategy).to receive(:system_command!).and_raise("Unexpected disk image conversion")
    end

    it "explains the failure and asks for a corrected image from the vendor" do
      expect { unpack_strategy.mount { nil } }.to raise_error(ErrorDuringExecution, <<~EOS)
        macOS refused to mount the disk image:
          #{path}
        Its filesystem may be damaged or inconsistent.
        Report this to the software vendor and request a corrected disk image.

        #{attach_error.message}
      EOS
    end

    it "preserves the command failure details without chaining the error" do
      error = begin
        unpack_strategy.mount { nil }
      rescue ErrorDuringExecution => e
        e
      end

      expect(error).to have_attributes(cmd: attach_error.cmd, exitstatus: 1, stderr:, cause: nil)
    end

    context "without the disk image warning" do
      let(:stderr) { "hdiutil: attach canceled\n" }

      it "preserves the original cancellation error" do
        expect { unpack_strategy.mount { nil } }.to raise_error(attach_error)
      end
    end

    context "without an attachment cancellation" do
      let(:stderr) { "There may be a problem with this disk image. Are you sure you want to open it?\n" }

      it "preserves the original failure" do
        expect { unpack_strategy.mount { nil } }.to raise_error(attach_error)
      end
    end
  end

  describe "#mount with hdiutil" do
    subject(:unpack_strategy) { described_class.new(path) }

    let(:path) { TEST_FIXTURE_DIR/"cask/container.dmg" }

    before { allow(described_class).to receive(:diskutil_image?).and_return(false) }

    def hdiutil(args) = receive(:run).with("hdiutil", hash_including(args:))

    def attached(mount_points)
      entities = [
        { "content-hint" => "GUID_partition_scheme" },
        *mount_points.map { |mount_point| { "mount-point" => mount_point.to_s } },
      ]
      command_result(success?: true, plist: { "system-entities" => entities })
    end

    it "yields each mounted volume and ejects it afterwards", :aggregate_failures do
      volume = mktmpdir
      allow(SystemCommand).to receive(:run).with("hdiutil", any_args).and_return(attached([volume]))
      allow(SystemCommand).to receive(:run).with("diskutil", hash_including(args: array_including("info")))
                                           .and_return(command_result(plist: { "DeviceNode" => "/dev/disk4s1" }))
      allow(SystemCommand).to receive(:run).with("umount", any_args).and_return(command_result)

      expect(SystemCommand).to receive(:run).with("diskutil", hash_including(args: ["eject", "/dev/disk4s1"]))
                                            .and_return(command_result)

      expect { |probe| unpack_strategy.mount(&probe) }
        .to yield_with_args([an_instance_of(UnpackStrategy::Dmg::Mount).and(have_attributes(path: volume))])
    end

    it "yields no volumes when attaching the image reports none" do
      allow(SystemCommand).to receive(:run).with("hdiutil", any_args)
                                           .and_return(command_result(success?: true, plist: nil))

      expect { |probe| unpack_strategy.mount(&probe) }.to yield_with_args([])
    end

    context "when the image presents a licence agreement" do
      let(:cdr_image) { satisfy { |image| image.is_a?(Pathname) && image.basename.to_s == "container.cdr" } }

      before do
        allow(SystemCommand).to receive(:run)
          .with("hdiutil", hash_including(input: "qn\n"))
          .and_return(command_result(success?: false, stdout: "LICENCE AGREEMENT\n"))
      end

      it "attaches a quietly converted copy of the image without agreeing to it", :aggregate_failures do
        expect(SystemCommand).to hdiutil(["convert", "-quiet", "-format", "UDTO", "-o", cdr_image,
                                          unpack_strategy.path])
          .ordered
          .and_return(command_result)
        expect(SystemCommand).to hdiutil(
          ["attach", "-plist", "-nobrowse", "-readonly", "-mountrandom", kind_of(Pathname), cdr_image],
        ).ordered.and_return(attached([]))

        expect { |probe| unpack_strategy.mount(&probe) }.to yield_with_args([])
      end

      it "prints the agreement and does not quieten the conversion in verbose mode", :aggregate_failures do
        allow(SystemCommand).to hdiutil(array_including("attach", cdr_image)).and_return(attached([]))

        expect(SystemCommand).to hdiutil(["convert", "-format", "UDTO", "-o", cdr_image, unpack_strategy.path])
          .and_return(command_result)

        expect { unpack_strategy.mount(verbose: true) { nil } }
          .to output(/Software License Agreement for '#{Regexp.escape(path.to_s)}':\nLICENCE AGREEMENT\n/).to_stdout
      end
    end
  end

  describe "::diskutil_image?", :needs_macos do
    it "is true on macOS 27.2" do
      allow(MacOS).to receive(:full_version).and_return(MacOSVersion.new("27.2"))
      expect(described_class.diskutil_image?).to be true
    end

    it "is false before macOS 27.2" do
      allow(MacOS).to receive(:full_version).and_return(MacOSVersion.new("27.0"))
      expect(described_class.diskutil_image?).to be false
    end
  end

  describe "#mount with diskutil" do
    def path = TEST_FIXTURE_DIR/"cask/container.dmg"

    let(:license_plist) do
      <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>resource-fork</key><dict>
        <key>LPic</key><array><dict><key>Data</key><data>AAAAAQAAAAAAAAAA</data></dict></array>
        </dict></dict></plist>
      XML
    end

    let(:licensed_path) { udif_image("licensed.dmg", license_plist) }

    before { allow(described_class).to receive(:diskutil_image?).and_return(true) }

    def attach_result
      instance_double(SystemCommand::Result, success?: true, plist: { "system-entities" => [] })
    end

    def refused_result
      instance_double(SystemCommand::Result, success?: false, stderr: "")
    end

    def udif_image(name, xml)
      trailer = "koly".b.ljust(512, "\0")
      trailer[216, 16] = [0, xml.bytesize].pack("Q>Q>")
      (mktmpdir/name).tap { |image| image.binwrite(xml.b + trailer) }
    end

    context "without a licence agreement" do
      let(:command_call) do
        receive(:system_command).with(
          "diskutil",
          args:         [
            "image", "attach", "--plist", "--readOnly", "--nobrowse",
            "--mountPoint", kind_of(Pathname), unpack_strategy.path
          ],
          env:          { "PAGER" => "true" },
          print_stderr: false,
          verbose:      false,
        ).and_return(attach_result)
      end

      let(:unpack_strategy) { described_class.new(path) }

      it "attaches the image without answering a prompt", :aggregate_failures do
        expect(unpack_strategy).to command_call
        expect(unpack_strategy).not_to receive(:system_command).with("hdiutil", any_args)

        unpack_strategy.mount { |mounts| expect(mounts).to be_empty }
      end
    end

    shared_context "with a license agreement" do
      let(:raw_image) { satisfy { |image| image.is_a?(Pathname) && image.extname == ".img" } }
    end

    context "with a license agreement and diskutil before attaching" do
      subject(:unpack_strategy) { described_class.new(licensed_path) }

      include_context "with a license agreement"

      let(:diskutil_command) do
        receive(:system_command).with(
          "diskutil",
          args:         ["image", "create", "from", "--format", "RAW", unpack_strategy.path, raw_image],
          env:          { "PAGER" => "true" },
          print_stderr: false,
          verbose:      false,
        ).ordered.and_return(result)
      end

      let(:hdiutil_command) do
        receive(:system_command).with(
          "diskutil",
          args:         [
            "image", "attach", "--plist", "--readOnly", "--nobrowse",
            "--mountPoint", kind_of(Pathname), raw_image
          ],
          env:          { "PAGER" => "true" },
          print_stderr: false,
          verbose:      false,
        ).ordered.and_return(result)
      end

      let(:result) { instance_double(SystemCommand::Result, success?: true, plist: { "system-entities" => [] }) }

      it "strips it", :aggregate_failures do
        expect(unpack_strategy).to diskutil_command
        expect(unpack_strategy).to hdiutil_command
        expect(unpack_strategy).not_to receive(:system_command).with("hdiutil", any_args)

        unpack_strategy.mount { |mounts| expect(mounts).to be_empty }
      end
    end

    context "with a license agreement and a single-quoted XML declaration" do
      subject(:unpack_strategy) do
        described_class.new(udif_image("quoted.dmg", license_plist.sub('"UTF-8"', "'UTF-8'")))
      end

      let(:result) { instance_double(SystemCommand::Result, success?: true, plist: { "system-entities" => [] }) }

      before do
        allow(unpack_strategy).to receive(:system_command)
          .with("diskutil", hash_including(args: array_including("attach")))
          .and_return(result)
      end

      it "strips the licence" do
        expect(unpack_strategy).to receive(:system_command)
          .with("diskutil", hash_including(args: array_including("create")))
          .and_return(result)
        unpack_strategy.mount { nil }
      end
    end

    context "with a license agreement when diskutil can't strip it" do
      subject(:unpack_strategy) { described_class.new(licensed_path) }

      include_context "with a license agreement"

      let(:attach_command) do
        receive(:system_command).with("diskutil", hash_including(args: array_including("create")))
                                .ordered
                                .and_return(failed_result)
      end

      let(:detach_command) do
        receive(:system_command)
          .with("hdiutil", hash_including(input: "qn\n"))
          .ordered
          .and_return(attach_result)
      end

      let(:failed_result) { instance_double(SystemCommand::Result, success?: false, stderr: "") }

      it "falls back to hdiutil", :aggregate_failures do
        expect(unpack_strategy).to attach_command
        expect(unpack_strategy).not_to receive(:system_command)
          .with("diskutil", hash_including(args: array_including("attach")))
        expect(unpack_strategy).to detach_command

        unpack_strategy.mount { |mounts| expect(mounts).to be_empty }
      end
    end

    context "with a license agreement and a refused RAW attachment" do
      subject(:unpack_strategy) { described_class.new(licensed_path) }

      include_context "with a license agreement"

      let(:raw_copies) { [] }

      before do
        allow(unpack_strategy).to receive(:system_command)
          .with("diskutil", hash_including(args: array_including("create"))) do |_executable, args:, **|
            raw_copies << args.last.tap { |image| image.write("") }
            instance_double(SystemCommand::Result, success?: true)
          end
        allow(unpack_strategy).to receive(:system_command)
          .with("diskutil", hash_including(args: array_including("attach")))
          .and_return(refused_result)
      end

      it "deletes the RAW copy before falling back", :aggregate_failures do
        expect(unpack_strategy).to receive(:system_command).with("hdiutil", any_args) do
          expect(raw_copies.last.exist?).to be(false)
          attach_result
        end
        unpack_strategy.mount { nil }
      end
    end

    context "when diskutil refuses the image" do
      let(:hdiutil_command) do
        receive(:system_command).with(
          "hdiutil",
          args:         [
            "attach", "-plist", "-nobrowse", "-readonly",
            "-mountrandom", kind_of(Pathname), unpack_strategy.path
          ],
          input:        "qn\n",
          print_stderr: false,
          verbose:      false,
        ).ordered.and_return(attach_result)
      end

      let(:unpack_strategy) { described_class.new(path) }

      it "falls back to hdiutil", :aggregate_failures do
        expect(unpack_strategy).to receive(:system_command).with("diskutil", any_args)
                                                           .ordered
                                                           .and_return(refused_result)
        expect(unpack_strategy).to hdiutil_command

        unpack_strategy.mount { |mounts| expect(mounts).to be_empty }
      end
    end
  end
end
