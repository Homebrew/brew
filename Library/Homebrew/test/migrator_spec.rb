# typed: true
# frozen_string_literal: true

require "migrator"
require "test/support/fixtures/testball"
require "tab"
require "keg"

RSpec.describe Migrator do
  sig { returns(Migrator) }
  subject(:migrator) { described_class.new(new_formula, old_formula.name) }

  let(:new_formula) { Testball.new("newname") }
  let(:old_formula) { Testball.new("oldname") }
  let(:old_keg_record) { HOMEBREW_CELLAR/"oldname/0.1" }
  let(:old_tab) { Tab.empty }
  let(:keg) { Keg.new(old_keg_record) }

  sig { returns(Pathname) }
  def new_keg_record = HOMEBREW_CELLAR/"newname/0.1"

  before do
    allow(new_formula).to receive(:oldnames).and_return(["oldname"])
    allow(Formulary).to receive(:factory).with("homebrew/core/oldname", any_args).and_return(old_formula)
    allow(Formulary).to receive(:factory).with("oldname", any_args).and_return(old_formula)
    allow(Formulary).to receive(:factory).with("newname", any_args).and_return(new_formula)

    example = RSpec.current_example
    raise "Unable to determine the current example" if example.nil?

    # do not create directories for error tests
    unless example.metadata.fetch(:description).to_s.start_with?("raises an error")
      (old_keg_record/"bin").mkpath

      %w[inside bindir].each do |file|
        FileUtils.touch old_keg_record/"bin/#{file}"
      end

      old_tab.tabfile = HOMEBREW_CELLAR/"oldname/0.1/INSTALL_RECEIPT.json"
      old_tab.source["path"] = "/oldname"
      old_tab.write

      keg.link
      keg.optlink

      (HOMEBREW_PINNED_KEGS/"oldname").make_relative_symlink old_keg_record

      migrator # needs to be evaluated eagerly

      (HOMEBREW_PREFIX/"bin").mkpath
    end
  end

  after do
    keg.unlink if !old_keg_record.parent.symlink? && old_keg_record.directory?

    if new_keg_record.directory?
      new_keg = Keg.new(new_keg_record)
      new_keg.unlink
    end
  end

  describe "::new" do
    it "raises an error if there is no old path" do
      expect do
        described_class.new(new_formula, "oldname")
      end.to raise_error(Migrator::MigratorNoOldpathError)
    end

    it "raises an error if the Taps differ" do
      keg = HOMEBREW_CELLAR/"oldname/0.1"
      keg.mkpath
      tab = Tab.empty
      tab.tabfile = HOMEBREW_CELLAR/"oldname/0.1/INSTALL_RECEIPT.json"
      tab.source["tap"] = "homebrew/core"
      tab.write

      expect do
        described_class.new(new_formula, "oldname")
      end.to raise_error(Migrator::MigratorDifferentTapsError)
    end

    it "raises an error suggesting the fully-qualified old name if it was installed from another tap" do
      keg = HOMEBREW_CELLAR/"oldname/0.1"
      keg.mkpath
      tab = Tab.empty
      tab.tabfile = keg/"INSTALL_RECEIPT.json"
      tab.source["tap"] = "user/repo"
      tab.write

      expect { described_class.new(new_formula, "oldname") }.to raise_error(
        Migrator::MigratorDifferentTapsError,
        %r{installed from user/repo\.\nPlease try to use fully-qualified user/repo/oldname to refer to the formula\.},
      )
    end

    it "updates the receipts of an old name that its tap migrated to the new formula's tap" do
      new_tap = Tap.fetch("newuser", "newrepo")
      old_tab.tap = "olduser/oldrepo"
      old_tab.write
      allow(Tap.fetch("olduser", "oldrepo")).to receive(:tap_migrations).and_return({ "oldname" => new_tap.name })
      allow(new_formula).to receive(:tap).and_return(new_tap)

      described_class.new(new_formula, "oldname")

      expect(Tab.for_keg(old_keg_record).tap).to eq(new_tap)
    end
  end

  specify "MigrationNeededError explains how to migrate" do
    expect(Migrator::MigrationNeededError.new("oldname", "newname").message).to eq <<~EOS
      oldname was renamed to newname and needs to be migrated by running:
        brew migrate oldname
    EOS
  end

  describe "::needs_migration?" do
    it "is true while the old name still has its own rack" do
      expect(described_class.needs_migration?(new_formula)).to be(true)
    end

    it "is false once the old name's rack is a symlink to the new one" do
      keg.unlink
      migrator.move_to_new_directory
      migrator.link_oldname_cellar

      expect(described_class.needs_migration?(new_formula)).to be(false)
    end
  end

  describe "::migrate_if_needed" do
    it "only prints what would be migrated during a dry run", :aggregate_failures do
      expect { described_class.migrate_if_needed(new_formula, force: false, dry_run: true) }
        .to output(/Would migrate formula oldname to newname/).to_stdout
      expect(new_keg_record).not_to exist
    end

    it "prints the error when a migration cannot be started" do
      old_tab.tap = "user/repo"
      old_tab.write

      expect { described_class.migrate_if_needed(new_formula, force: false) }
        .to output(%r{Error: .*old name oldname was installed from user/repo\.}).to_stderr
    end
  end

  describe "directory migration" do
    before do
      keg.unlink
      migrator.move_to_new_directory
    end

    specify "#move_to_new_directory", :aggregate_failures do
      expect(new_keg_record).to be_a_directory
      expect(new_keg_record/"bin").to be_a_directory
      expect(new_keg_record/"bin/inside").to be_a_file
      expect(new_keg_record/"bin/bindir").to be_a_file
      expect(old_keg_record).not_to be_a_directory
    end
  end

  it "refuses to merge directories when a conflicting file cannot be removed" do
    keg.unlink
    (new_keg_record/"bin").mkpath
    FileUtils.touch new_keg_record/"bin/inside"
    (old_keg_record/"bin").chmod 0555

    expect { migrator.move_to_new_directory }
      .to raise_error(SystemExit)
      .and output(%r{/bin/inside already exists\.\n.*Remove .* manually}m).to_stderr
  ensure
    (old_keg_record/"bin").chmod 0755
  end

  describe "directory migration into an existing new rack" do
    before do
      keg.unlink
      (new_keg_record/"bin").mkpath
      (new_keg_record/"bin/inside").write "new"
      (old_keg_record/"share").mkpath
      FileUtils.touch old_keg_record/"share/doc"

      migrator.move_to_new_directory
    end

    it "merges the old kegs into the new ones without replacing the new name's files", :aggregate_failures do
      expect((new_keg_record/"bin/inside").read).to eq("new")
      expect(new_keg_record/"bin/bindir").to be_a_file
      expect(new_keg_record/"share/doc").to be_a_file
      expect(old_keg_record).not_to exist
    end
  end

  specify "#backup_oldname_cellar", :aggregate_failures do
    FileUtils.rm_r(old_keg_record.parent)
    (new_keg_record/"bin").mkpath

    migrator.backup_oldname_cellar

    expect(old_keg_record/"bin").to be_a_directory
    expect(old_keg_record/"bin").to be_a_directory
  end

  describe "pinned formulae" do
    subject(:expected_relative) { new_keg_record.relative_path_from HOMEBREW_PINNED_KEGS }

    before do
      (new_keg_record/"bin").mkpath
      expected_relative

      migrator.repin
    end

    specify "#repin", :aggregate_failures do
      expect(migrator.new_pin_record).to be_a_symlink
      expect(migrator.new_pin_record.readlink).to eq(expected_relative)
      expect(migrator.old_pin_record).not_to exist
    end
  end

  specify "#unlink_oldname", :aggregate_failures do
    expect(HOMEBREW_LINKED_KEGS.children.count).to eq(1)
    expect((HOMEBREW_PREFIX/"opt").children.count).to eq(1)

    migrator.unlink_oldname

    expect(HOMEBREW_LINKED_KEGS).not_to exist
    expect(HOMEBREW_LIBRARY/"bin").not_to exist
  end

  specify "#unlink_newname", :aggregate_failures do
    (new_keg_record/"bin").mkpath
    FileUtils.touch new_keg_record/"bin/newtool"
    new_keg = Keg.new(new_keg_record)
    new_keg.link

    expect { migrator.unlink_newname }.to output(/Temporarily unlinking newname/).to_stdout
    expect(new_keg).not_to be_linked
    expect(HOMEBREW_PREFIX/"bin/newtool").not_to be_a_symlink
  end

  describe "linking the new name" do
    before do
      keg.unlink
      keg.uninstall

      (new_keg_record/"bin").mkpath
    end

    specify "#link_newname" do
      %w[inside bindir].each { |file| FileUtils.touch new_keg_record/"bin"/file }

      migrator.link_newname

      expect([HOMEBREW_LINKED_KEGS.children.count, (HOMEBREW_PREFIX/"opt").children.count]).to all(eq(1))
    end

    context "when the formula is keg-only" do
      before { allow(new_formula).to receive(:keg_only?).and_return(true) }

      it "only creates the opt link", :aggregate_failures do
        migrator.link_newname

        expect(HOMEBREW_PREFIX/"opt/newname").to be_a_symlink
        expect(HOMEBREW_LINKED_KEGS/"newname").not_to exist
      end

      it "reports a failure to create the opt link" do
        opt = HOMEBREW_PREFIX/"opt"
        opt.mkpath
        opt.chmod 0555

        expect { migrator.link_newname }
          .to raise_error(Keg::DirectoryNotWritableError)
          .and output("Error: Failed to create #{opt}/newname\n").to_stderr
      ensure
        opt&.chmod 0755
      end
    end

    it "explains how to retry when a conflicting directory cannot be overwritten" do
      FileUtils.touch new_keg_record/"bin/inside"
      (HOMEBREW_PREFIX/"bin/inside/conflict").mkpath

      expect { migrator.link_newname }
        .to output(/You can try again using:\n  brew link newname\n/).to_stdout
        .and output("Error: The `brew link` step did not complete successfully.\n").to_stderr
    end

    it "lists the possibly conflicting files with a dry run when linking reports a conflict", :aggregate_failures do
      new_keg = Keg.new(new_keg_record)
      conflict = Keg::ConflictError.new(new_keg, Pathname("bin/inside"), HOMEBREW_PREFIX/"bin/inside",
                                        Errno::EEXIST.new)
      allow(Keg).to receive(:new).with(new_keg_record).and_return(new_keg)
      allow(new_keg).to receive(:link).with(overwrite: true, verbose: false).and_raise(conflict)

      expect(new_keg).to receive(:link).with(dry_run: true, overwrite: true, verbose: false)
      expect { migrator.link_newname }
        .to raise_error(Keg::ConflictError)
        .and output(%r{Could not symlink bin/inside\n.*Possible conflicting files are:\n}m).to_stdout
        .and output("Error: The `brew link` step did not complete successfully.\n").to_stderr
    end

    context "when another version of the new name is already linked" do
      def other_new_keg_record = HOMEBREW_CELLAR/"newname/0.2"

      before do
        other_new_keg_record.mkpath
        Keg.new(other_new_keg_record).link
      end

      it "reports the unexpected error and leaves the new keg unlinked", :aggregate_failures do
        expect { migrator.link_newname }
          .to raise_error(Keg::AlreadyLinkedError)
          .and output(/^Cannot link newname\nAnother version is already linked: #{other_new_keg_record}\n/).to_stdout
          .and output("Error: An unexpected error occurred during linking\n").to_stderr
        expect(Keg.new(new_keg_record)).not_to be_linked
      end

      it "prints the backtrace in debug mode" do
        allow(Context).to receive(:current).and_return(Context::ContextStruct.new(debug: true))

        expect { migrator.link_newname }
          .to raise_error(Keg::AlreadyLinkedError)
          .and output(%r{already linked: .*keg/link\.rb:\d+}m).to_stdout
          .and output(/unexpected error/).to_stderr
      end
    end
  end

  specify "#link_oldname_opt" do
    new_keg_record.mkpath
    migrator.link_oldname_opt
    expect((HOMEBREW_PREFIX/"opt/oldname").realpath).to eq(new_keg_record.realpath)
  end

  specify "#link_oldname_cellar" do
    (new_keg_record/"bin").mkpath
    keg.unlink
    keg.uninstall
    migrator.link_oldname_cellar
    expect((HOMEBREW_CELLAR/"oldname").realpath).to eq(new_keg_record.parent.realpath)
  end

  describe "receipt updates" do
    before do
      (new_keg_record/"bin").mkpath
      tab = Tab.empty
      tab.tabfile = HOMEBREW_CELLAR/"newname/0.1/INSTALL_RECEIPT.json"
      tab.source["path"] = "/path/that/must/be/changed/by/update_tabs"
      tab.write
      migrator.update_tabs
    end

    specify "#update_tabs" do
      expect(Tab.for_keg(new_keg_record).source["path"]).to eq(new_formula.path.to_s)
    end
  end

  describe "#migrate" do
    before do
      tab = Tab.empty
      tab.tabfile = HOMEBREW_CELLAR/"oldname/0.1/INSTALL_RECEIPT.json"
      tab.source["path"] = old_formula.path.to_s
      tab.write

      migrator.migrate
    end

    it "moves the keg and updates its receipt", :aggregate_failures do
      expect(new_keg_record).to exist
      expect(old_keg_record.parent).to be_a_symlink
      expect((HOMEBREW_CELLAR/"oldname").realpath).to eq(new_keg_record.parent.realpath)
      expect(Tab.for_keg(new_keg_record).source["path"]).to eq(new_formula.path.to_s)
    end

    it "updates the links to the migrated keg", :aggregate_failures do
      expect(HOMEBREW_LINKED_KEGS/"oldname").not_to exist
      expect((HOMEBREW_LINKED_KEGS/"newname").realpath).to eq(new_keg_record.realpath)
      expect(old_keg_record.realpath).to eq(new_keg_record.realpath)
      expect((HOMEBREW_PREFIX/"opt/oldname").realpath).to eq(new_keg_record.realpath)
      expect((HOMEBREW_PINNED_KEGS/"newname").realpath).to eq(new_keg_record.realpath)
    end
  end

  describe "#migrate with an outdated formula" do
    before { allow(new_formula).to receive(:outdated?).and_return(true) }

    it "warns that the new name should be upgraded" do
      expect { migrator.migrate }
        .to output(/Warning: newname is outdated\..*brew upgrade newname\n/m).to_stderr
    end
  end

  describe "#migrate when interrupted" do
    before { allow(new_formula).to receive(:outdated?).and_raise(Interrupt) }

    it "restores the old name", :aggregate_failures do
      migrator.migrate

      expect(old_keg_record.parent).not_to be_a_symlink
      expect(old_keg_record/"bin/inside").to be_a_file
      expect(new_keg_record.parent).not_to exist
      expect(HOMEBREW_PINNED_KEGS/"oldname").to be_a_symlink
      expect(HOMEBREW_PINNED_KEGS/"newname").not_to exist
      expect(keg).to be_linked
    end
  end

  describe "#migrate when a step fails" do
    before { allow(new_formula).to receive(:outdated?).and_raise("boom") }

    it "reports the failure and restores the old name", :aggregate_failures do
      expect { migrator.migrate }
        .to output(/^boom\nBacking up\.\.\.\n/).to_stdout
        .and output("Error: The migration did not complete successfully.\n").to_stderr
      expect(old_keg_record/"bin/inside").to be_a_file
      expect(new_keg_record.parent).not_to exist
    end

    it "prints the backtrace in debug mode" do
      allow(Context).to receive(:current).and_return(Context::ContextStruct.new(debug: true))

      expect { migrator.migrate }
        .to output(%r{^boom\n.*migrator/directories\.rb:\d+.*^Backing up\.\.\.\n}m).to_stdout
        .and output(/did not complete/).to_stderr
    end
  end

  describe "unlinking the old opt path" do
    before { new_keg_record.mkpath }

    specify "#unlinik_oldname_opt" do
      old_opt_record = HOMEBREW_PREFIX/"opt/oldname"
      old_opt_record.unlink if old_opt_record.symlink?
      old_opt_record.make_relative_symlink(new_keg_record)
      migrator.unlink_oldname_opt
      expect(old_opt_record).not_to be_a_symlink
    end
  end

  describe "unlinking the old Cellar path" do
    before do
      new_keg_record.mkpath
      keg.unlink
      keg.uninstall
    end

    specify "#unlink_oldname_cellar" do
      old_keg_record.parent.make_relative_symlink(new_keg_record.parent)
      migrator.unlink_oldname_cellar
      expect(old_keg_record.parent).not_to be_a_symlink
    end
  end

  specify "#backup_oldname_cellar after uninstall" do
    (new_keg_record/"bin").mkpath
    keg.unlink
    keg.uninstall
    migrator.backup_oldname_cellar
    expect(old_keg_record.subdirs).not_to be_empty
  end

  describe "receipt backups" do
    before do
      tab = Tab.empty
      tabfile = HOMEBREW_CELLAR/"oldname/0.1/INSTALL_RECEIPT.json"
      tab.tabfile = tabfile
      tab.source["path"] = "/should/be/the/same"
      tab.write
      migrator = described_class.new(new_formula, "oldname")
      tabfile.delete
      migrator.backup_old_tabs
    end

    specify "#backup_old_tabs" do
      expect(Tab.for_keg(old_keg_record).source["path"]).to eq("/should/be/the/same")
    end
  end

  describe "#backup_oldname" do
    def expect_oldname_backup
      migrator.backup_oldname
      expect(old_keg_record.parent).to be_a_directory
      expect(old_keg_record.parent.subdirs).not_to be_empty
      expect(HOMEBREW_LINKED_KEGS/"oldname").to exist
      expect(HOMEBREW_PREFIX/"opt/oldname").to exist
      expect(HOMEBREW_PINNED_KEGS/"oldname").to be_a_symlink
      expect(keg).to be_linked
    end

    context "when cellar exists" do
      it "backs up the old name", :aggregate_failures do
        migrator.backup_oldname
        expect(old_keg_record.parent).to be_a_directory
        expect(old_keg_record.parent.subdirs).not_to be_empty
        expect(HOMEBREW_LINKED_KEGS/"oldname").to exist
        expect(HOMEBREW_PREFIX/"opt/oldname").to exist
        expect(HOMEBREW_PINNED_KEGS/"oldname").to be_a_symlink
        expect(keg).to be_linked
      end
    end

    context "when cellar is removed" do
      it "backs up the old name", :aggregate_failures do
        (new_keg_record/"bin").mkpath
        keg.unlink
        keg.uninstall
        migrator.backup_oldname
        expect(old_keg_record.parent).to be_a_directory
        expect(old_keg_record.parent.subdirs).not_to be_empty
        expect(HOMEBREW_LINKED_KEGS/"oldname").to exist
        expect(HOMEBREW_PREFIX/"opt/oldname").to exist
        expect(HOMEBREW_PINNED_KEGS/"oldname").to be_a_symlink
        expect(keg).to be_linked
      end
    end

    context "when cellar is linked" do
      it "backs up the old name", :aggregate_failures do
        (new_keg_record/"bin").mkpath
        keg.unlink
        keg.uninstall
        old_keg_record.parent.make_relative_symlink(new_keg_record.parent)
        expect_oldname_backup
      end
    end

    context "when the migration created the new rack" do
      it "removes the new name's kegs" do
        (new_keg_record/"bin").mkpath

        migrator.backup_oldname

        expect(new_keg_record.parent).not_to exist
      end
    end

    context "when the new rack existed before the migration" do
      it "unlinks but keeps the new name's kegs", :aggregate_failures do
        new_keg_path = HOMEBREW_CELLAR/"newname/0.2"
        (new_keg_path/"bin").mkpath
        FileUtils.touch new_keg_path/"bin/newtool"
        existing_rack_migrator = described_class.new(new_formula, "oldname")
        Keg.new(new_keg_path).link

        existing_rack_migrator.backup_oldname

        expect(HOMEBREW_PREFIX/"bin/newtool").not_to be_a_symlink
        expect(new_keg_path/"bin/newtool").to be_a_file
      end
    end

    context "when the old keg cannot be linked again" do
      it "leaves it unlinked and raises the error", :aggregate_failures do
        keg.unlink
        FileUtils.touch HOMEBREW_PREFIX/"bin/inside"

        expect { migrator.backup_oldname }.to raise_error(Keg::ConflictError)
        expect(keg).not_to be_linked
        expect(HOMEBREW_PREFIX/"bin/bindir").not_to be_a_symlink
      end
    end

    context "when the old keg was only linked into opt" do
      it "restores the opt link without linking the keg", :aggregate_failures do
        keg.unlink
        opt_only_migrator = described_class.new(new_formula, "oldname")
        keg.remove_opt_record

        opt_only_migrator.backup_oldname

        expect(keg).to be_optlinked
        expect(keg).not_to be_linked
      end
    end
  end
end
