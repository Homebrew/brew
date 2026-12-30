# typed: strict
# frozen_string_literal: true

RSpec.describe "utils/lock_sh/ruby_lock_file_descriptor.rb", :integration_test, type: :system do
  sig { returns(Pathname) }
  let(:lock_file) { mktmpdir/"brew.lock" }

  sig { returns(T.nilable(Integer)) }
  def lock_exit_status
    ruby_script(TEST_FIXTURE_DIR/"scripts/lock_file_descriptor.rb", lock_file.to_s).last.exitstatus
  end

  it "locks an unlocked file" do
    expect(lock_exit_status).to eq(0)
  end

  it "fails when another process holds the lock" do
    lock_file.open("w") do |file|
      file.flock(File::LOCK_EX)

      expect(lock_exit_status).to eq(1)
    end
  end
end
