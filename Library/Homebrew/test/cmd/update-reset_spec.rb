# typed: strict
# frozen_string_literal: true

require "open3"

RSpec.describe "brew update-reset", type: :system do
  # Keep each Sorbet signature with its let declaration.
  # rubocop:disable RSpec/ScatteredLet
  sig { returns(Pathname) }
  let(:repository) { mktmpdir/"repository" }

  sig { returns(String) }
  let(:update_reset) do
    <<~SH
      source "#{HOMEBREW_LIBRARY_PATH}/cmd/update-reset.sh"
      git -c init.defaultBranch=main init -q "#{repository}-remote"
      git -C "#{repository}-remote" -c user.name=Homebrew -c user.email=homebrew@example.com \\
        commit -q --allow-empty -m init
      git clone -q "#{repository}-remote" "#{repository}"
      homebrew-update-reset "#{repository}"
    SH
  end
  # rubocop:enable RSpec/ScatteredLet

  it_behaves_like "a documented command", "update-reset", shell: true

  it "hides `git` output" do
    output, = Open3.capture2e({ "HOMEBREW_VERBOSE" => nil }, "/bin/bash", "-c", update_reset)

    expect(output).to eq("==> Fetching #{repository}...\n==> Resetting #{repository}...\n")
  end

  it "shows `git` output when verbose" do
    output, = Open3.capture2e({ "HOMEBREW_VERBOSE" => "1" }, "/bin/bash", "-c", update_reset)

    expect(output).to include("Reset branch 'main'")
  end
end
