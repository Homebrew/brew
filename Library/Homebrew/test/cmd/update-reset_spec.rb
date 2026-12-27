# typed: strict
# frozen_string_literal: true

require "open3"

RSpec.describe "brew update-reset", type: :system do
  it_behaves_like "a documented command", "update-reset", shell: true

  test_each(%w[--unknown -x]) do |option|
    it "rejects the unknown option `#{option}`" do
      stdout, stderr, status = Open3.capture3(
        { "HOMEBREW_LIBRARY" => HOMEBREW_LIBRARY_PATH.parent.to_s },
        "/bin/bash", "-c", <<~BASH, "bash", option, "not-a-repository"
          source "${HOMEBREW_LIBRARY}/Homebrew/cmd/update-reset.sh"
          brew() { echo "brew $*"; }
          homebrew-update-reset "$@"
        BASH
      )

      expect([stdout, stderr, status.exitstatus])
        .to eq(["brew help update-reset\n", "Error: Unknown option: #{option}\n", 1])
    end
  end
end
