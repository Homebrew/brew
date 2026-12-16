# typed: strict
# frozen_string_literal: true

require "open3"

RSpec.describe "brew --repository", type: :system do
  it_behaves_like "a documented command", "--repository", shell: true

  context "with a tap repository" do
    sig { returns([String, String, Process::Status]) }
    let(:command_result) do
      Open3.capture3(
        {
          "HOMEBREW_LIBRARY"    => ENV.fetch("HOMEBREW_LIBRARY"),
          "HOMEBREW_REPOSITORY" => ENV.fetch("HOMEBREW_REPOSITORY"),
        },
        "/bin/bash", "-c", <<~SH,
          source "$1"
          homebrew---repository
          homebrew---repository foo/bar foo/homebrew-bar
        SH
        "bash", (HOMEBREW_LIBRARY_PATH/"cmd/--repository.sh").to_s
      )
    end

    it "prints Homebrew and Tap repositories", :aggregate_failures do
      stdout, stderr, status = command_result
      expect(status).to be_success
      expect(stdout).to eq(<<~EOS)
        #{ENV.fetch("HOMEBREW_REPOSITORY")}
        #{ENV.fetch("HOMEBREW_LIBRARY")}/Taps/foo/homebrew-bar
        #{ENV.fetch("HOMEBREW_LIBRARY")}/Taps/foo/homebrew-bar
      EOS
      expect(stderr).to be_empty
    end
  end
end
