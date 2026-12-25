# typed: strict
# frozen_string_literal: true

RSpec.shared_context "with dependant prefetch" do
  sig { returns(FormulaInstaller) }
  let(:dependant_installer) { FormulaInstaller.new(prefetch_formula("dependant")) }

  sig { params(name: String).returns(Formula) }
  def prefetch_formula(name)
    formula(name, url: "https://brew.sh/#{name}-0.1.tar.gz")
  end

  sig {
    params(formula_installer: FormulaInstaller, download_queue: Homebrew::DownloadQueue,
           dependants: Homebrew::Upgrade::Dependents, metadata_only: T::Boolean).void
  }
  def expect_prelude_fetch(formula_installer, download_queue, dependants, metadata_only: false)
    expect(Homebrew::DownloadQueue).to receive(:new).ordered.and_return(download_queue)
    expect(formula_installer).to receive(:download_queue=).with(download_queue).ordered
    if metadata_only
      expect(formula_installer).to receive(:prelude_fetch).ordered.with(metadata_only: true)
    else
      expect(formula_installer).to receive(:prelude_fetch).ordered.with(no_args)
    end
    expect(Homebrew::Upgrade).to receive(:dependants).ordered.and_return(dependants)
  end

  sig { params(download_queue: Homebrew::DownloadQueue, installers: T::Array[FormulaInstaller]).void }
  def expect_formula_downloads(download_queue, installers)
    expect(Homebrew::Install).to receive(:enqueue_formulae)
      .with(installers, download_queue:)
      .ordered
      .and_return(installers)
    expect(download_queue).to receive(:fetch).ordered
    expect(download_queue).to receive(:shutdown).ordered
  end

  sig {
    params(dependants: Homebrew::Upgrade::Dependents, installer: FormulaInstaller, formula: Formula,
           options: T::Boolean).void
  }
  def expect_dependant_upgrade(dependants, installer, formula, **options)
    expect(Homebrew::Upgrade).to receive(:upgrade_dependents)
      .with(dependants, anything, hash_including(cleanup: false, prefetched_formula_installers: [installer]))
      .ordered
      .and_return([installer.formula])
    expect(Homebrew::Install).to receive(:finish_installation)
      .with(formulae: [formula, installer.formula], casks: [], display_times: false, **options)
      .ordered
  end

  sig {
    params(formula_installer: FormulaInstaller, dependant_installer: FormulaInstaller,
           dependants: Homebrew::Upgrade::Dependents).void
  }
  def expect_dependant_prefetch(formula_installer, dependant_installer, dependants)
    download_queue = instance_double(Homebrew::DownloadQueue, fetch: nil, shutdown: nil, failed_downloads: [])
    expect_prelude_fetch(formula_installer, download_queue, dependants)
    expect(Homebrew::Upgrade).to receive(:dependent_formula_installers)
      .ordered
      .and_return([dependant_installer])
    expect_formula_downloads(download_queue, [formula_installer, dependant_installer])
  end
end
