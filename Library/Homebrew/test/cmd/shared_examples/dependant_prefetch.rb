# typed: strict
# frozen_string_literal: true

RSpec.shared_context "with dependant prefetch" do
  sig { params(name: String).returns(Formula) }
  def prefetch_formula(name)
    formula(name, url: "https://brew.sh/#{name}-0.1.tar.gz")
  end

  sig {
    params(formula_installer: FormulaInstaller, dependant_installer: FormulaInstaller,
           dependants: Homebrew::Upgrade::Dependents).void
  }
  def expect_dependant_prefetch(formula_installer, dependant_installer, dependants)
    download_queue = instance_double(Homebrew::DownloadQueue, fetch: nil, shutdown: nil, failed_downloads: [])
    expect(Homebrew::DownloadQueue).to receive(:new).ordered.and_return(download_queue)
    expect(formula_installer).to receive(:download_queue=).with(download_queue).ordered
    expect(formula_installer).to receive(:prelude_fetch).with(no_args).ordered
    expect(Homebrew::Upgrade).to receive(:dependants).ordered.and_return(dependants)
    expect(Homebrew::Upgrade).to receive(:dependent_formula_installers)
      .ordered
      .and_return([dependant_installer])
    expect(Homebrew::Install).to receive(:enqueue_formulae)
      .with([formula_installer, dependant_installer], download_queue:)
      .ordered
      .and_return([formula_installer, dependant_installer])
    expect(download_queue).to receive(:fetch).ordered
    expect(download_queue).to receive(:shutdown).ordered
  end
end
