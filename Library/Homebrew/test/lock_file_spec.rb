# typed: true
# frozen_string_literal: true

require "lock_file"

RSpec.describe LockFile do
  subject(:lock_file) { described_class.new(:lock, Pathname("foo")) }

  let(:lock_file_copy) { described_class.new(:lock, Pathname("foo")) }

  describe "#lock" do
    it "rejects symlinks instead of creating their targets" do
      lock_file.path.make_symlink(mktmpdir/"target")

      expect { lock_file.lock }.to raise_error(Errno::ELOOP)
    end

    it "ensures the lock file is created", :aggregate_failures do
      expect(lock_file.path).not_to exist
      lock_file.lock
      expect(lock_file.path).to exist
    end

    it "does not raise an error when the same instance is locked multiple times" do
      lock_file.lock

      expect { lock_file.lock }.not_to raise_error
    end

    it "raises an error if another instance is already locked" do
      lock_file.lock

      expect do
        lock_file_copy.lock
      end.to raise_error(OperationInProgressError)
    end

    it "retries until it locks the file that is on disk" do
      expect(lock_file.path).to receive(:exist?).twice.and_return(false, true)

      lock_file.lock
    end

    # Deferring the interrupt can't be observed in-process, as RSpec owns the
    # `INT` handler that `ignore_interrupts` traps.
    it "ignores interrupts while locking" do
      expect(Utils::Interrupts).to receive(:ignore).and_call_original

      lock_file.lock
    end
  end

  describe "#unlock" do
    it "does not raise an error when already unlocked" do
      expect { lock_file.unlock }.not_to raise_error
    end

    it "unlocks when locked" do
      lock_file.lock
      lock_file.unlock

      expect { lock_file_copy.lock }.not_to raise_error
    end

    test_each([false, true]) do |replaced|
      context "with a missing lock file and replaced=#{replaced}" do
        before do
          lock_file.lock
          lock_file.path.unlink
          lock_file_copy.lock if replaced

          lock_file.unlock(unlink: true)
        end

        after do
          lock_file.unlock
          lock_file_copy.unlock
        end

        it "unlocks the lock" do
          expect(lock_file.path.exist?).to eq(replaced)
        end
      end
    end

    context "with a lock held by the original instance" do
      before { lock_file.lock }

      it "allows deleting a lock file only by the instance that locked it", :aggregate_failures do
        expect([lock_file.path, lock_file_copy.path]).to all(exist)
        lock_file_copy.unlock(unlink: true)
        expect([lock_file.path, lock_file_copy.path]).to all(exist)
        lock_file.unlock(unlink: true)
        expect(lock_file.path).not_to exist
      end
    end
  end
end
