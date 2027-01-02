# typed: strict
# frozen_string_literal: true

RSpec.describe Homebrew do
  it "does not require slow dependencies unnecessarily", :integration_test do
    expect do
      brew "verify-undefined",
           "HOMEBREW_SORBET_RECURSIVE" => nil,
           "HOMEBREW_SORBET_RUNTIME"   => nil
    end
      .to not_to_output.to_stdout
      .and not_to_output.to_stderr
      .and be_a_success
  end

  it "leaves `PATH` entries that cannot be expanded out of `ORIGINAL_PATHS`", :integration_test do
    commands = mktmpdir
    (commands/"brew-original-paths.rb").write("puts ORIGINAL_PATHS\n")
    FileUtils.chmod "+x", commands/"brew-original-paths.rb"
    paths = [commands, "~homebrew-no-such-user/bin", commands/"last"].join(File::PATH_SEPARATOR)

    expect { brew "original-paths", "PATH" => paths }
      .to output(start_with("#{commands}\n#{commands}/last\n")).to_stdout
      .and not_to_output.to_stderr
      .and be_a_success
  end

  describe "::owner_uid" do
    it "is the user that owns the brew executable" do
      expect(described_class.owner_uid).to eq(HOMEBREW_BREW_FILE.stat.uid)
    end
  end

  describe "::auto_update_command?" do
    it "is true only for a command that auto-updates", :aggregate_failures do
      ENV.delete("HOMEBREW_AUTO_UPDATE_COMMAND")
      expect(described_class.auto_update_command?).to be(false)

      ENV["HOMEBREW_AUTO_UPDATE_COMMAND"] = "1"
      expect(described_class.auto_update_command?).to be(true)
    end
  end
end
