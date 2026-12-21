# typed: true
# frozen_string_literal: true

require "cmd/tab"
require "cmd/shared_examples/args_parse"
require "tab"

RSpec.describe Homebrew::Cmd::TabCmd do
  def installed_on_request?(formula)
    # `brew` subprocesses can change the tab, invalidating the cached values.
    Tab.clear_cache
    Tab.for_formula(formula).installed_on_request
  end

  def cask_installed_on_request?(cask)
    # `brew` subprocesses can change the tab, invalidating the cached values.
    Cask::Tab.clear_cache
    cask.tab.installed_on_request
  end

  it_behaves_like "parseable arguments"

  context "with a formula and cask without a receipt" do
    let(:cask) { Cask::CaskLoader.from_path(cask_path("local-caffeine")) }

    let(:tab_path) { cask.metadata_main_container_path/AbstractTab::FILENAME }

    let(:message) do
      /foo is now marked as installed on request.*local-caffeine is now marked as installed on request/m
    end

    before do
      setup_test_formula "foo", tab_attributes: { "installed_on_request" => false }
      InstallHelper.install_with_caskfile(cask)
    end

    it "marks both as installed on request", :aggregate_failures, :cask, :integration_test do
      expect(tab_path).not_to exist
      expect { brew "tab", "--installed-on-request", "foo", cask.token }
        .to output(message).to_stdout.and not_to_output.to_stderr.and be_a_success
      expect(tab_path).to exist
      expect([installed_on_request?(Formula["foo"]), cask_installed_on_request?(cask)]).to eq([true, true])
    end
  end

  context "with an installed cask without a receipt" do
    let(:cask) { Cask::CaskLoader.from_path(cask_path("local-caffeine")) }

    let(:tab_path) { cask.metadata_main_container_path/AbstractTab::FILENAME }

    let(:unmarked) { /local-caffeine is already marked as not installed on request/ }

    before do
      InstallHelper.install_with_caskfile(cask)
    end

    def mark_cask(cask, flag)
      cmd = described_class.new([flag, "--cask", cask.token])
      allow(cmd.args.named).to receive(:to_formulae_to_casks).and_return([[], [cask]])
      cmd.run
    end

    def expect_cask_mark(flag, message, expected)
      expect { mark_cask(cask, flag) }.to output(message).to_stdout.and not_to_output.to_stderr
      expect(tab_path).to exist
      expect(cask_installed_on_request?(cask)).to be(expected)
    end

    it "marks or unmarks a Cask as installed on request with a missing tab", :aggregate_failures, :cask do
      expect(tab_path).not_to exist
      expect_cask_mark("--installed-on-request", /local-caffeine is now marked as installed on request/, true)
      tab_path.delete
      Cask::Tab.clear_cache
      expect_cask_mark("--no-installed-on-request", unmarked, false)
    end

    context "when the cask updates its app" do
      let(:cask) { Cask::CaskLoader.from_path(cask_path("auto-updates")) }

      it "does not record the app's versions as installed ones", :cask do
        stub_cask_bundle_version(cask.config.appdir/"MyFancyApp.app", short_version: "2.65", bundle_version: "2065")
        mark_cask(cask, "--installed-on-request")
        expect(JSON.parse(tab_path.read)["source"]).not_to include("bundle_short_version", "bundle_version")
      end
    end
  end
end
