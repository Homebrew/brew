# typed: true
# frozen_string_literal: true

require "downloadable"

RSpec.describe Downloadable::VerificationCache do
  subject(:cache) { described_class.new }

  let(:file) { HOMEBREW_CACHE/"downloads/digest-cache-test.tar.gz" }
  let(:checksum) { Checksum.new(Digest::SHA256.hexdigest("contents")) }

  before do
    file.dirname.mkpath
    file.write("contents")
  end

  it "hashes an unchanged file at most once across verifications and digest reads", :aggregate_failures do
    expect(Digest::SHA256).to receive(:file).once.and_call_original

    cache.verify(file, checksum)
    cache.verify(file, checksum)
    expect(cache.sha256(file)).to eq(checksum.hexdigest)
  end

  it "hashes a file again when its contents change on disk" do
    cache.sha256(file)
    file.write("changed contents")

    expect(cache.sha256(file)).to eq(Digest::SHA256.hexdigest("changed contents"))
  end

  context "with a replacement file of the same size and modification time" do
    before do
      modification_time = Time.utc(2026, 1, 1)
      File.utime(modification_time, modification_time, file)
      cache.sha256(file)
      replacement = file.dirname/"replacement.tar.gz"
      replacement.write("CONTENTS")
      File.utime(modification_time, modification_time, replacement)
      FileUtils.mv(replacement, file)
    end

    it "hashes the file again" do
      expect(cache.sha256(file)).to eq(Digest::SHA256.hexdigest("CONTENTS"))
    end
  end

  context "with a checksum mismatch" do
    let(:bad_checksum) { Checksum.new("bad0" * 16) }
    let(:mismatch) { have_attributes(actual: checksum).and be_a(ChecksumMismatchError) }

    it "raises for a checksum mismatch without rehashing the unchanged file", :aggregate_failures do
      expect(Digest::SHA256).to receive(:file).once.and_call_original
      2.times do
        expect { cache.verify(file, bad_checksum) }.to raise_error(mismatch)
      end
    end
  end

  context "when verifying through a symlink" do
    let(:symlink) { file.dirname/"digest-cache-symlink.tar.gz" }

    before do
      FileUtils.rm_f(symlink)
      FileUtils.ln_s(file, symlink)
    end

    it "reuses the digest of a file already hashed at its real path" do
      expect(Digest::SHA256).to receive(:file).once.and_call_original

      cache.verify(file, checksum)
      cache.verify(symlink, checksum)
    end
  end

  it "hashes a file again after its remembered digest is invalidated", :aggregate_failures do
    expect(Digest::SHA256).to receive(:file).twice.and_call_original

    cache.sha256(file)
    cache.invalidate!(file)
    expect(cache.sha256(file)).to eq(checksum.hexdigest)
  end

  describe "::check_repeated_hashing" do
    before do
      ENV["HOMEBREW_CHECK_REPEATED_HASHING"] = "1"
    end

    it "raises when an unchanged file is rehashed without the cache being involved" do
      file.sha256

      expect { file.sha256 }.to raise_error(Downloadable::VerificationCache::RepeatedHashingError)
    end

    it "raises when a file already hashed through the cache is rehashed directly" do
      cache.sha256(file)

      expect { file.sha256 }.to raise_error(Downloadable::VerificationCache::RepeatedHashingError)
    end

    it "allows repeated digest reads through the cache" do
      cache.sha256(file)

      expect(cache.sha256(file)).to eq(checksum.hexdigest)
    end
  end
end
