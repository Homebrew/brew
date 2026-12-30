# typed: strict
# frozen_string_literal: true

require "cask/quarantine"
require "os/mac/ffi"

RSpec.describe Cask::Quarantine, :needs_macos do
  describe "::check_quarantine_support" do
    it "reports a broken xattr" do
      allow(described_class).to receive(:xattr).and_return(nil)

      expect(described_class.check_quarantine_support).to eq([:xattr_broken, nil])
    end
  end

  describe "::cask!" do
    sig { returns(Pathname) }
    def download_path = Pathname("/tmp/Test.dmg")

    sig { params(null: T::Boolean).returns(RSpec::Mocks::InstanceVerifyingDouble) }
    def pointer(null: false) = instance_double(Fiddle::Pointer, null?: null)

    sig { void }
    def quarantine_download
      cask = instance_double(Cask::Cask, url: "https://example.com/download", homepage: "https://example.com")
      described_class.cask!(cask:, download_path:)
    end

    before do
      allow(described_class).to receive(:available?).and_return(true)
      allow(described_class).to receive(:detect).with(download_path).and_return(false)
      allow(MacOS::FFI::CoreFoundation).to receive_messages(
        release:                          nil,
        string_create:                    pointer,
        url_create_with_file_system_path: pointer,
        dictionary_create:                pointer,
      )
      allow(MacOS::FFI::LaunchServices).to receive_messages(
        quarantine_agent_name_key:    pointer,
        quarantine_type_key:          pointer,
        quarantine_type_web_download: pointer,
        quarantine_data_url_key:      pointer,
        quarantine_origin_url_key:    pointer,
      )
    end

    it "raises an error when the path string cannot be created" do
      allow(MacOS::FFI::CoreFoundation).to receive(:string_create).with(download_path.to_s)
                                                                  .and_return(pointer(null: true))

      expect { quarantine_download }
        .to raise_error(Cask::CaskQuarantineError, /Failed to create CFString for path/)
    end

    it "raises an error when the file URL cannot be created" do
      allow(MacOS::FFI::CoreFoundation).to receive(:url_create_with_file_system_path)
        .and_return(pointer(null: true))

      expect { quarantine_download }
        .to raise_error(Cask::CaskQuarantineError, /Failed to create CFURL for path/)
    end

    it "raises an error when the quarantine dictionary cannot be created" do
      allow(MacOS::FFI::CoreFoundation).to receive(:dictionary_create).and_return(pointer(null: true))

      expect { quarantine_download }
        .to raise_error(Cask::CaskQuarantineError, /Failed to create quarantine dictionary/)
    end
  end
end
