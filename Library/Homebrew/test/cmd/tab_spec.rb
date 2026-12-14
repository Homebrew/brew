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

  it "marks a Formula and Cask as installed on request", :aggregate_failures, :cask, :integration_test do
    setup_test_formula "foo",
                       tab_attributes: { "installed_on_request" => false }
    foo = Formula["foo"]

    cask = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
    InstallHelper.install_with_caskfile(cask)
    tab_path = cask.metadata_main_container_path/AbstractTab::FILENAME

    expect(tab_path).not_to exist

    expect { brew "tab", "--installed-on-request", "foo", cask.token }
      .to output(/foo is now marked as installed on request.*local-caffeine is now marked as installed on request/m)
      .to_stdout
      .and not_to_output.to_stderr
      .and be_a_success
    expect(installed_on_request?(foo)).to be true
    expect(tab_path).to exist
    expect(cask_installed_on_request?(cask)).to be true
  end

  context "with an installed cask without a receipt" do
    let(:cask) { Cask::CaskLoader.from_path(cask_path("local-caffeine")) }

    let(:tab_path) { cask.metadata_main_container_path/AbstractTab::FILENAME }

    before do
      InstallHelper.install_with_caskfile(cask)
    end

    def mark_cask(cask, flag)
      cmd = described_class.new([flag, "--cask", cask.token])
      allow(cmd.args.named).to receive(:to_formulae_to_casks).and_return([[], [cask]])
      cmd.run
    end

    it "marks or unmarks a Cask as installed on request with a missing tab", :aggregate_failures, :cask do
      expect(tab_path).not_to exist

      expect { mark_cask(cask, "--installed-on-request") }
        .to output(/local-caffeine is now marked as installed on request/).to_stdout
        .and not_to_output.to_stderr
      expect(tab_path).to exist
      expect(cask_installed_on_request?(cask)).to be true

      tab_path.delete
      Cask::Tab.clear_cache

      expect { mark_cask(cask, "--no-installed-on-request") }
        .to output(/local-caffeine is already marked as not installed on request/).to_stdout
        .and not_to_output.to_stderr
      expect(tab_path).to exist
      expect(cask_installed_on_request?(cask)).to be false
    end
  end
end
