# typed: strict
# frozen_string_literal: true

require "os/mac/ffi/core_foundation"

RSpec.describe MacOS::FFI::CoreFoundation, :needs_macos do
  it "provides non-null dictionary callbacks and the quarantine key", :aggregate_failures do
    expect(described_class.type_dictionary_key_call_backs.null?).to be(false)
    expect(described_class.type_dictionary_value_call_backs.null?).to be(false)
    expect(described_class.url_quarantine_properties_key.null?).to be(false)
  end

  it "creates a string and dictionary" do
    described_class.with_release_pool do |pool|
      string = pool.track(described_class.string_create("/tmp"))
      dictionary = pool.track(described_class.dictionary_create({ string => string }))
      expect([string.null?, dictionary.null?]).to eq([false, false])
    end
  end

  it "creates a file URL" do
    described_class.with_release_pool do |pool|
      string = pool.track(described_class.string_create("/tmp"))
      url = pool.track(described_class.url_create_with_file_system_path(string))
      expect(url.null?).to be(false)
    end
  end

  describe ".with_release_pool" do
    sig { returns(T::Array[Fiddle::Pointer]) }
    subject(:released) { [] }

    sig { returns(T::Array[Fiddle::Pointer]) }
    let(:pointers) { [Fiddle::Pointer.new(1), Fiddle::Pointer.new(2)] }

    before { allow(described_class).to receive(:release) { |ptr| released << ptr } }

    it "returns the result of the block" do
      expect(described_class.with_release_pool { |_pool| "result" }).to eq("result")
    end

    it "releases tracked objects in reverse order once the block finishes", :aggregate_failures do
      described_class.with_release_pool do |pool|
        expect(pointers.map { |pointer| pool.track(pointer) }).to eq(pointers)
        expect(released).to be_empty
      end
      expect(released).to eq(pointers.reverse)
    end

    context "with a failing release pool block" do
      sig { returns(NilClass) }
      subject(:run_pool) do
        described_class.with_release_pool do |pool|
          pool.track(pointer)
          raise "release pool test error"
        end
      end

      sig { returns(Fiddle::Pointer) }
      let(:pointer) { Fiddle::Pointer.new(1) }

      it "releases tracked objects when the block raises", :aggregate_failures do
        expect { run_pool }.to raise_error("release pool test error")
        expect(released).to eq([pointer])
      end
    end

    it "does not track NULL pointers", :aggregate_failures do
      described_class.with_release_pool { |pool| expect(pool.track(Fiddle::Pointer.new(0)).null?).to be(true) }

      expect(released).to be_empty
    end
  end
end
