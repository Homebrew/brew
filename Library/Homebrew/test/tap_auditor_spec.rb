# typed: true
# frozen_string_literal: true

require "tap_auditor"

RSpec.describe Homebrew::TapAuditor, "#audit" do
  subject(:problems) do
    auditor.audit
    auditor.problems
  end

  let(:tap) { Tap.fetch("homebrew", "foo") }
  let(:tap_path) { tap.path }
  let(:auditor) { described_class.new(tap, strict: false) }

  def write_cask(token, path = tap_path/"Casks"/"#{token}.rb")
    path.dirname.mkpath
    path.write <<~RUBY
      cask "#{token}" do
        version "1.0"
        url "https://brew.sh/#{token}-1.0.dmg"
        name "#{token.capitalize} Cask"
        homepage "https://brew.sh"
      end
    RUBY
  end

  def write_formula(name, path = tap_path/"Formula"/"#{name}.rb")
    path.dirname.mkpath
    path.write <<~RUBY
      class #{name.capitalize} < Formula
        url "https://brew.sh/#{name}-1.0.tar.gz"
        version "1.0"
      end
    RUBY
  end

  def write_alias(alias_name, formula_name)
    alias_path = tap_path/"Aliases"/alias_name
    alias_path.dirname.mkpath
    FileUtils.ln_s tap_path/"Formula"/"#{formula_name}.rb", alias_path
  end

  before do
    tap_path.mkpath
    tap.clear_cache
  end

  it "skips the autobump lookup for official taps" do
    expect(tap).not_to receive(:autobump)
    auditor.audit
  end

  it "reports a JSON file that cannot be parsed" do
    (tap_path/"tap_migrations.json").write "{"

    expect(problems.map { |problem| problem[:message] }).to eq(["tap_migrations.json contains invalid JSON"])
  end

  context "with an audit exceptions list" do
    def write_list(list)
      list_path = tap_path/"audit_exceptions/example_allowlist.json"
      list_path.dirname.mkpath
      list_path.write JSON.generate(list)
    end

    before do
      write_formula("foo")
      write_alias("bar", "foo")
      write_cask("baz")
    end

    it "accepts the formula names, aliases and cask tokens of the tap" do
      write_list(%w[foo bar baz])

      expect(problems).to be_empty
    end

    it "reports the names that are not in the tap" do
      write_list({ "foo" => "1.0", "qux" => "2.0", "quux" => "3.0" })

      expect(problems.map { |problem| problem[:message] }).to eq([<<~EOS])
        audit_exceptions/example_allowlist.json references
        formulae or casks that are not found in the homebrew/foo tap.
        Invalid formulae or casks: qux, quux
      EOS
    end

    it "reports a list that is neither an array nor an object" do
      write_list("foo")

      expect(problems.map { |problem| problem[:message] }).to eq([<<~EOS])
        audit_exceptions/example_allowlist.json should contain a JSON array
        of formula names or a JSON object mapping formula names to values
      EOS
    end
  end

  context "with cask_renames.json" do
    let(:cask_renames_path) { tap_path/"cask_renames.json" }
    let(:renames_data) { {} }

    before do
      cask_renames_path.write JSON.pretty_generate(renames_data)
    end

    context "when .rb extension in old cask name (key)" do
      let(:renames_data) { { "oldcask.rb" => "newcask" } }

      before do
        write_cask("newcask")
      end

      it "detects the invalid format" do
        expect(problems.map { |problem| problem[:message] }).to eq([<<~EOS])
          cask_renames.json contains entries with '.rb' file extensions.
          Rename entries should use formula/cask names only, without '.rb' extensions.
          Invalid entries: "oldcask.rb": "newcask"
        EOS
      end
    end

    context "when .rb extension in new cask name (value)" do
      let(:renames_data) { { "oldcask" => "newcask.rb" } }

      before do
        write_cask("newcask")
      end

      it "detects the invalid format", :aggregate_failures do
        expect(problems.map { |problem| problem[:message] }).to contain_exactly(<<~FIRST, <<~SECOND)
          cask_renames.json contains entries with '.rb' file extensions.
          Rename entries should use formula/cask names only, without '.rb' extensions.
          Invalid entries: "oldcask": "newcask.rb"
        FIRST
          cask_renames.json contains renames to casks that do not exist in the homebrew/foo tap.
          Invalid targets: newcask.rb
        SECOND
      end
    end

    context "when missing target cask" do
      let(:renames_data) { { "oldcask" => "nonexistent" } }

      it "detects the missing target" do
        expect(problems.map { |problem| problem[:message] }).to eq([<<~EOS])
          cask_renames.json contains renames to casks that do not exist in the homebrew/foo tap.
          Invalid targets: nonexistent
        EOS
      end
    end

    context "with chained renames" do
      let(:renames_data) do
        {
          "oldcask" => "newcask",
          "newcask" => "finalcask",
        }
      end

      before do
        write_cask("finalcask")
      end

      it "detects the chained renames" do
        expect(problems.map { |problem| problem[:message] }).to eq([<<~EOS])
          cask_renames.json contains chained renames that should be collapsed.
          Chained renames don't work automatically; each old name should point directly to the final target:
            "oldcask": "finalcask" (instead of chained rename)
        EOS
      end
    end

    context "with multi-level chained renames" do
      let(:renames_data) do
        {
          "oldcask"          => "newcask",
          "newcask"          => "intermediatecask",
          "intermediatecask" => "finalcask",
        }
      end

      before do
        write_cask("intermediatecask")
        write_cask("finalcask")
      end

      it "suggests final target", :aggregate_failures do
        expect(problems.count).to eq(2)

        chained_problem = problems.find { |p| p[:message].include?("chained renames") }
        expect(chained_problem[:message]).to eq(
          <<~EOS,
            cask_renames.json contains chained renames that should be collapsed.
            Chained renames don't work automatically; each old name should point directly to the final target:
              "oldcask": "finalcask" (instead of chained rename)
              "newcask": "finalcask" (instead of chained rename)
          EOS
        )

        conflict_problem = problems.find { |p| p[:message].include?("conflict") }
        expect(conflict_problem[:message]).to eq(
          <<~EOS,
            cask_renames.json contains old names that conflict with existing casks in the homebrew/foo tap.
            Renames only work after the old casks are deleted. Conflicting names: intermediatecask
          EOS
        )
      end
    end

    context "with chained renames where intermediates don't exist" do
      let(:renames_data) do
        {
          "veryoldcask"      => "intermediatecask",
          "intermediatecask" => "finalcask",
        }
      end

      before do
        write_cask("finalcask")
      end

      it "reports chained rename error, not invalid target error" do
        expect(problems.map { |problem| problem[:message] }).to eq([<<~EOS])
          cask_renames.json contains chained renames that should be collapsed.
          Chained renames don't work automatically; each old name should point directly to the final target:
            "veryoldcask": "finalcask" (instead of chained rename)
        EOS
      end
    end

    context "when old name conflicts with existing cask" do
      let(:renames_data) { { "newcask" => "anothercask" } }

      before do
        write_cask("newcask")
        write_cask("anothercask")
      end

      it "detects the conflict" do
        expect(problems.map { |problem| problem[:message] }).to eq([<<~EOS])
          cask_renames.json contains old names that conflict with existing casks in the homebrew/foo tap.
          Renames only work after the old casks are deleted. Conflicting names: newcask
        EOS
      end
    end

    context "with correct rename entries" do
      let(:renames_data) { { "oldcask" => "newcask" } }

      before do
        write_cask("newcask")
      end

      it "passes validation" do
        rename_problems = problems.select { |p| p[:message].include?("cask_renames") }
        expect(rename_problems).to be_empty
      end
    end
  end

  context "with formula_renames.json" do
    let(:formula_renames_path) { tap_path/"formula_renames.json" }
    let(:renames_data) { {} }

    before do
      formula_renames_path.write JSON.pretty_generate(renames_data)
    end

    context "when .rb extension in formula rename keys" do
      let(:renames_data) { { "oldformula.rb" => "newformula" } }

      before do
        write_formula("newformula")
      end

      it "detects the invalid format" do
        expect(problems.map { |problem| problem[:message] }).to eq([<<~EOS])
          formula_renames.json contains entries with '.rb' file extensions.
          Rename entries should use formula/cask names only, without '.rb' extensions.
          Invalid entries: "oldformula.rb": "newformula"
        EOS
      end
    end

    context "with chained formula renames" do
      let(:renames_data) do
        {
          "oldformula" => "newformula",
          "newformula" => "finalformula",
        }
      end

      before do
        write_formula("finalformula")
      end

      it "detects the chained renames" do
        expect(problems.map { |problem| problem[:message] }).to eq([<<~EOS])
          formula_renames.json contains chained renames that should be collapsed.
          Chained renames don't work automatically; each old name should point directly to the final target:
            "oldformula": "finalformula" (instead of chained rename)
        EOS
      end
    end

    context "when an old formula name is also an alias" do
      let(:renames_data) { { "oldformula" => "newformula" } }

      before do
        write_formula("newformula")
        write_alias("oldformula", "newformula")
      end

      it "reports the duplicate" do
        expect(problems.map { |problem| problem[:message] })
          .to eq(["The following should either be an alias or a rename, not both: oldformula"])
      end
    end

    context "with correct formula rename entries" do
      let(:renames_data) { { "oldformula" => "newformula" } }

      before do
        write_formula("newformula")
      end

      it "passes validation" do
        rename_problems = problems.select { |p| p[:message].include?("formula_renames") }
        expect(rename_problems).to be_empty
      end
    end
  end
end
