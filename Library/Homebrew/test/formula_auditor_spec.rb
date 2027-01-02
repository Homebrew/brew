# typed: true
# frozen_string_literal: true

require "formula_auditor"
require "git_repository"
require "securerandom"

RSpec.describe Homebrew::FormulaAuditor do
  def origin_tap_path = HOMEBREW_TAP_DIRECTORY/"homebrew/homebrew-foo"
  def origin_formula_path = origin_tap_path/"Formula/foo.rb"
  def tap_path = HOMEBREW_TAP_DIRECTORY/"homebrew/homebrew-bar"
  def formula_path = tap_path/"Formula/foo.rb"

  include FileUtils
  include Test::Helper::Formula

  # These specs audit formula content loaded from fixture taps cloned over local
  # paths, not tap trust, so treat those taps as trusted when loading formulae.
  before { allow(Homebrew::Trust).to receive(:trusted_tap?).and_return(true) }

  def formula_auditor(name, text, options = {})
    path = mktmpdir/"#{name}.rb"
    path.open("w") do |f|
      f.write text
    end

    formula = Formulary.from_path(path)

    if options.key? :tap_audit_exceptions
      tap = Tap.fetch("test/tap")
      allow(tap).to receive(:audit_exceptions).and_return(options[:tap_audit_exceptions])
      allow(formula).to receive(:tap).and_return(tap)
      options.delete :tap_audit_exceptions
    end

    Homebrew::FormulaAuditor.new(formula, **options)
  end

  def formula_gsub(before, after = "")
    text = formula_path.read
    text.gsub! before, after
    formula_path.unlink
    formula_path.write text
  end

  def test_formula_source(name:, compatibility_version: nil, revision: 0, depends_on: [])
    class_name = name.gsub(/[^0-9a-z]/i, "_").split("_").reject(&:empty?).map(&:capitalize).join
    class_name = "TestFormula#{SecureRandom.hex(2)}" if class_name.empty?

    lines = []
    lines << "class #{class_name} < Formula"
    lines << '  desc "Test formula"'
    lines << '  homepage "https://brew.sh"'
    lines << %Q(  url "https://brew.sh/#{name}-1.0.tar.gz")
    lines << '  sha256 "31cccfc6630528db1c8e3a06f6decf2a370060b982841cfab2b8677400a5092e"'
    lines << "  compatibility_version #{compatibility_version}" if compatibility_version
    lines << "  revision #{revision}" if revision.positive?
    Array(depends_on).each { |dep| lines << %Q(  depends_on "#{dep}") }
    lines << "  def install"
    lines << "    bin.mkpath"
    lines << "  end"
    lines << "end"
    "#{lines.join("\n")}\n"
  end

  def formula_gsub_origin_commit(before, after = "")
    text = origin_formula_path.read
    text.gsub!(before, after)
    origin_formula_path.unlink
    origin_formula_path.write text

    origin_tap_path.cd do
      system "git", "commit", "-am", "commit"
    end

    tap_path.cd do
      system "git", "fetch"
      system "git", "reset", "--hard", "origin/HEAD"
    end
  end

  describe "#problems" do
    it "reuses formula source when creating multiple auditors" do
      auditor = formula_auditor "foo", <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
        end
      RUBY
      expect(auditor.formula.path).not_to receive(:open)

      2.times { described_class.new(auditor.formula) }
    end

    it "is empty by default" do
      fa = formula_auditor "foo", <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
        end
      RUBY

      expect(fa.problems).to be_empty
    end
  end

  describe "#audit" do
    def audit_messages(**options)
      offense = Homebrew::Style::Offense.new(
        "message" => "Style problem", "corrected" => false, "location" => { "line" => 1 },
      )
      fa = formula_auditor "Foo", <<~RUBY, { style_offenses: [offense] }.merge(options)
        class Foo < Formula
          url "https://brew.sh/Foo-1.0.tgz"
        end
      RUBY
      fa.audit
      fa.problems.map { |problem| problem[:message] }
    end

    it "only runs the audits named in `only`" do
      expect(audit_messages(only: ["name"])).to eq(["Formula name 'Foo' must not contain uppercase letters."])
    end

    it "does not run the audits named in `except`" do
      expect(audit_messages(only: ["name", "style"], except: ["name"])).to eq(["Style problem"])
    end
  end

  describe "#audit_text" do
    it "reports unscoped commands only inside the formula test" do
      auditor = formula_auditor "foo", <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"

          test do
            shell_output(%q(foo --help))
          end

          def install
            system "foo"
          end
        end
      RUBY
      auditor.audit_text
      expect(auditor.problems).to contain_exactly(a_hash_including(message: /Fully scope test `shell_output`/))
    end
  end

  describe "#audit_homepage" do
    before do
      allow(Date).to receive(:today).and_return(Date.new(2026, 7, 26))
      allow(DevelopmentTools).to receive(:curl_handles_most_https_certificates?).and_return(true)
    end

    it "skips homepages browsed by a human less than a year ago" do
      fa = formula_auditor "foo", <<~RUBY, online: true
        class Foo < Formula
          homepage "https://brew.sh", browsed: "2025-07-27"
          url "https://brew.sh/foo-1.0.tar.gz"
        end
      RUBY

      expect(fa).not_to receive(:curl_check_http_content)
      fa.audit_homepage
    end

    it "audits homepages browsed by a human a year ago" do
      fa = formula_auditor "foo", <<~RUBY, online: true
        class Foo < Formula
          homepage "https://brew.sh", browsed: "2025-07-26"
          url "https://brew.sh/foo-1.0.tar.gz"
        end
      RUBY

      expect(fa).to receive(:curl_check_http_content)
      fa.audit_homepage
    end

    it "audits homepages with a future browser check date" do
      fa = formula_auditor "foo", <<~RUBY, online: true
        class Foo < Formula
          homepage "https://brew.sh", browsed: "2026-07-27"
          url "https://brew.sh/foo-1.0.tar.gz"
        end
      RUBY

      expect(fa).to receive(:curl_check_http_content)
      fa.audit_homepage
    end

    it "audits homepages with Homebrew curl when the head spec uses it" do
      fa = formula_auditor "foo", <<~RUBY, online: true
        class Foo < Formula
          homepage "https://brew.sh"
          url "https://brew.sh/foo-1.0.tar.gz"
          head "https://brew.sh/foo.tar.gz", using: :homebrew_curl
        end
      RUBY

      expect(fa).to receive(:curl_check_http_content)
        .with("https://brew.sh", anything, hash_including(use_homebrew_curl: true))
      fa.audit_homepage
    end
  end

  def homepage_auditor(**options)
    formula_auditor "foo", <<~RUBY, { core_tap: true, new_formula: true }.merge(options)
      class Foo < Formula
        homepage "https://brew.sh"
        url "https://brew.sh/foo-1.0.tar.gz"
      end
    RUBY
  end

  describe "#audit_homepage_domain_age" do
    let(:domain_problem) { "`homepage` domain `brew.sh` was registered on 2026-07-01" }

    it "reports newly registered homepage domains" do
      allow(SharedAudits).to receive(:new_domain_problem).with("https://brew.sh").and_return(domain_problem)

      fa = homepage_auditor
      fa.audit_homepage_domain_age

      expect(fa.problems.first[:message]).to eq(domain_problem)
    end

    it "accepts established homepage domains" do
      allow(SharedAudits).to receive(:new_domain_problem).and_return(nil)

      fa = homepage_auditor
      fa.audit_homepage_domain_age

      expect(fa.problems).to be_empty
    end

    it "does not check existing formulae" do
      fa = homepage_auditor new_formula: false

      expect(SharedAudits).not_to receive(:new_domain_problem)
      fa.audit_homepage_domain_age
    end

    it "does not check formulae outside homebrew/core" do
      fa = homepage_auditor core_tap: false

      expect(SharedAudits).not_to receive(:new_domain_problem)
      fa.audit_homepage_domain_age
    end
  end

  describe "#audit_bottle_spec" do
    def bottle_auditor(manifest_sha256, **options)
      fa = formula_auditor "foo", <<~RUBY, **options
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"

          bottle do
            #{manifest_sha256}
            sha256 cellar: :any, arm64_tahoe: "#{"a" * 64}"
          end
        end
      RUBY
      fa.audit_bottle_spec
      fa
    end

    it "requires homebrew/core bottle blocks to pin their manifest" do
      expect(bottle_auditor("", core_tap: true).problems.first[:message]).to include("keep the `manifest_sha256`")
    end

    it "accepts a homebrew/core bottle block that pins its manifest and another tap's that does not" do
      auditors = [bottle_auditor("manifest_sha256 \"#{"b" * 64}\"", core_tap: true), bottle_auditor("")]

      expect(auditors.flat_map(&:problems)).to be_empty
    end

    it "discourages bottle blocks in new homebrew/core formulae" do
      expect(bottle_auditor("", core_tap: true, new_formula: true).new_formula_problems.first[:message])
        .to eq("New formulae in homebrew/core should not have a `bottle do` block")
    end
  end

  describe "#audit_self_submission" do
    let(:self_submission_problem) { "Self-submitted (a commit author's email address matches brew.sh)" }

    it "reports self-submissions without a git forge repository" do
      allow(SharedAudits).to receive(:self_submission_problem)
        .with({ homepage: "https://brew.sh", url: "https://brew.sh/foo-1.0.tar.gz", head: nil })
        .and_return(self_submission_problem)

      fa = homepage_auditor online: true
      fa.audit_self_submission

      expect(fa.new_formula_problems.first[:message]).to eq(self_submission_problem)
    end

    it "does not check existing formulae" do
      fa = homepage_auditor new_formula: false

      expect(SharedAudits).not_to receive(:self_submission_problem)
      fa.audit_self_submission
    end
  end

  describe "#audit_livecheck_required" do
    let(:livecheck_required_problem) { "New formulae must have a working `livecheck` block" }

    it "reports new formulae without a working livecheck" do
      allow(SharedAudits).to receive(:livecheck_required_problem).and_return(livecheck_required_problem)

      fa = homepage_auditor
      fa.audit_livecheck_required

      expect(fa.new_formula_problems.first[:message]).to eq(livecheck_required_problem)
    end

    it "does not check existing formulae" do
      fa = homepage_auditor new_formula: false

      expect(SharedAudits).not_to receive(:livecheck_required_problem)
      fa.audit_livecheck_required
    end
  end

  describe "#audit_license" do
    let(:spdx_license_data) { SPDX.license_data }
    let(:spdx_exception_data) { SPDX.exception_data }

    before do
      allow(GitHub::API).to receive(:open_rest)
        .with("https://api.github.com/repos/cask/cask/license")
        .and_return("license" => { "spdx_id" => "GPL-3.0" })
    end

    it "does not check if the formula is not a new formula" do
      fa = formula_auditor "foo", <<~RUBY, new_formula: false
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
        end
      RUBY

      fa.audit_license
      expect(fa.problems).to be_empty
    end

    it "detects no license info" do
      fa = formula_auditor "foo", <<~RUBY, spdx_license_data:, new_formula: true, core_tap: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
        end
      RUBY

      fa.audit_license
      expect(fa.problems.first[:message]).to match "Formulae in homebrew/core must specify a license."
    end

    it "detects if license is not a standard spdx-id" do
      fa = formula_auditor "foo", <<~RUBY, spdx_license_data:, new_formula: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          license "zzz"
        end
      RUBY

      fa.audit_license
      expect(fa.problems.first[:message]).to match <<~EOS
        Formula foo contains non-standard SPDX licenses: ["zzz"].
        For a list of valid licenses check: https://spdx.org/licenses/
      EOS
    end

    it "detects if license is a deprecated spdx-id" do
      fa = formula_auditor "foo", <<~RUBY, spdx_license_data:, new_formula: true, strict: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          license "GPL-1.0"
        end
      RUBY

      fa.audit_license
      expect(fa.problems.first[:message]).to eq <<~EOS
        Formula foo contains deprecated SPDX licenses: ["GPL-1.0"].
        You may need to add `-only` or `-or-later` for GNU licenses (e.g. `GPL`, `LGPL`, `AGPL`, `GFDL`).
        For a list of valid licenses check: https://spdx.org/licenses/
      EOS
    end

    it "detects if license with AND contains a non-standard spdx-id" do
      fa = formula_auditor "foo", <<~RUBY, spdx_license_data:, new_formula: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          license all_of: ["MIT", "zzz"]
        end
      RUBY

      fa.audit_license
      expect(fa.problems.first[:message]).to match <<~EOS
        Formula foo contains non-standard SPDX licenses: ["zzz"].
        For a list of valid licenses check: https://spdx.org/licenses/
      EOS
    end

    it "detects if license array contains a non-standard spdx-id" do
      fa = formula_auditor "foo", <<~RUBY, spdx_license_data:, new_formula: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          license any_of: ["0BSD", "zzz", "MIT"]
        end
      RUBY

      fa.audit_license
      expect(fa.problems.first[:message]).to match <<~EOS
        Formula foo contains non-standard SPDX licenses: ["zzz"].
        For a list of valid licenses check: https://spdx.org/licenses/
      EOS
    end

    it "detects if license array contains a deprecated spdx-id" do
      fa = formula_auditor "foo", <<~RUBY, spdx_license_data:, new_formula: true, strict: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          license any_of: ["0BSD", "GPL-1.0", "MIT"]
        end
      RUBY

      fa.audit_license
      expect(fa.problems.first[:message]).to eq <<~EOS
        Formula foo contains deprecated SPDX licenses: ["GPL-1.0"].
        You may need to add `-only` or `-or-later` for GNU licenses (e.g. `GPL`, `LGPL`, `AGPL`, `GFDL`).
        For a list of valid licenses check: https://spdx.org/licenses/
      EOS
    end

    it "verifies that a license info is a standard spdx id" do
      fa = formula_auditor "foo", <<~RUBY, spdx_license_data:, new_formula: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          license "0BSD"
        end
      RUBY

      fa.audit_license
      expect(fa.problems).to be_empty
    end

    it "verifies that a license info with plus is a standard spdx id" do
      fa = formula_auditor "foo", <<~RUBY, spdx_license_data:, new_formula: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          license "0BSD+"
        end
      RUBY

      fa.audit_license
      expect(fa.problems).to be_empty
    end

    it "allows :public_domain license" do
      fa = formula_auditor "foo", <<~RUBY, spdx_license_data:, new_formula: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          license :public_domain
        end
      RUBY

      fa.audit_license
      expect(fa.problems).to be_empty
    end

    it "verifies that a license info with multiple licenses are standard spdx ids" do
      fa = formula_auditor "foo", <<~RUBY, spdx_license_data:, new_formula: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          license any_of: ["0BSD", "MIT"]
        end
      RUBY

      fa.audit_license
      expect(fa.problems).to be_empty
    end

    it "verifies that a license info with exceptions are standard spdx ids" do
      formula_text = <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          license "Apache-2.0" => { with: "LLVM-exception" }
        end
      RUBY
      fa = formula_auditor("foo", formula_text, new_formula: true,
                           spdx_license_data:, spdx_exception_data:)

      fa.audit_license
      expect(fa.problems).to be_empty
    end

    it "verifies that a license array contains only standard spdx id" do
      fa = formula_auditor "foo", <<~RUBY, spdx_license_data:, new_formula: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          license any_of: ["0BSD", "GPL-3.0-only"]
        end
      RUBY

      fa.audit_license
      expect(fa.problems).to be_empty
    end

    it "verifies that a license array contains only standard spdx id with plus" do
      fa = formula_auditor "foo", <<~RUBY, spdx_license_data:, new_formula: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          license any_of: ["0BSD+", "GPL-3.0-only"]
        end
      RUBY

      fa.audit_license
      expect(fa.problems).to be_empty
    end

    it "verifies that a license array with AND contains only standard spdx ids" do
      fa = formula_auditor "foo", <<~RUBY, spdx_license_data:, new_formula: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          license any_of: ["0BSD", { all_of: ["GPL-3.0-only", "MIT"] }]
        end
      RUBY

      fa.audit_license
      expect(fa.problems).to be_empty
    end

    it "checks online and verifies that a standard license id is the same " \
       "as what is indicated on its GitHub repo" do
      formula_text = <<~RUBY
        class Cask < Formula
          url "https://github.com/cask/cask/archive/v0.8.4.tar.gz"
          head "https://github.com/cask/cask.git", branch: "main"
          license "GPL-3.0-or-later"
        end
      RUBY
      fa = formula_auditor "cask", formula_text, spdx_license_data:,
                           online: true, core_tap: true, new_formula: true

      fa.audit_license
      expect(fa.problems).to be_empty
    end

    it "checks online and verifies that a standard license id with AND is the same " \
       "as what is indicated on its GitHub repo" do
      formula_text = <<~RUBY
        class Cask < Formula
          url "https://github.com/cask/cask/archive/v0.8.4.tar.gz"
          head "https://github.com/cask/cask.git", branch: "main"
          license all_of: ["GPL-3.0-or-later", "MIT"]
        end
      RUBY
      fa = formula_auditor "cask", formula_text, spdx_license_data:,
                           online: true, core_tap: true, new_formula: true

      fa.audit_license
      expect(fa.problems).to be_empty
    end

    it "checks online and verifies that a standard license id with WITH is the same " \
       "as what is indicated on its GitHub repo" do
      formula_text = <<~RUBY
        class Cask < Formula
          url "https://github.com/cask/cask/archive/v0.8.4.tar.gz"
          head "https://github.com/cask/cask.git", branch: "main"
          license "GPL-3.0-or-later" => { with: "LLVM-exception" }
        end
      RUBY
      fa = formula_auditor("cask", formula_text, online: true, core_tap: true, new_formula: true,
                           spdx_license_data:, spdx_exception_data:)

      fa.audit_license
      expect(fa.problems).to be_empty
    end

    it "verifies that a license exception has standard spdx ids" do
      formula_text = <<~RUBY
        class Cask < Formula
          url "https://github.com/cask/cask/archive/v0.8.4.tar.gz"
          head "https://github.com/cask/cask.git", branch: "main"
          license "GPL-3.0-or-later" => { with: "zzz" }
        end
      RUBY
      fa = formula_auditor("cask", formula_text, core_tap: true, new_formula: true,
                           spdx_license_data:, spdx_exception_data:)

      fa.audit_license
      expect(fa.problems.first[:message]).to match <<~EOS
        Formula cask contains invalid or deprecated SPDX license exceptions: ["zzz"].
        For a list of valid license exceptions check:
          https://spdx.org/licenses/exceptions-index.html
      EOS
    end

    it "verifies that a license exception has non-deprecated spdx ids" do
      deprecated_spdx_exception = "Nokia-Qt-exception-1.1"
      formula_text = <<~RUBY
        class Cask < Formula
          url "https://github.com/cask/cask/archive/v0.8.4.tar.gz"
          head "https://github.com/cask/cask.git", branch: "main"
          license "GPL-3.0-or-later" => { with: "#{deprecated_spdx_exception}" }
        end
      RUBY
      fa = formula_auditor("cask", formula_text, core_tap: true, new_formula: true,
                           spdx_license_data:, spdx_exception_data:)

      fa.audit_license
      expect(fa.problems.first[:message]).to match <<~EOS
        Formula cask contains invalid or deprecated SPDX license exceptions: ["#{deprecated_spdx_exception}"].
        For a list of valid license exceptions check:
          https://spdx.org/licenses/exceptions-index.html
      EOS
    end

    it "checks online and verifies that a standard license id is in the same exempted license group " \
       "as what is indicated on its GitHub repo" do
      fa = formula_auditor "cask", <<~RUBY, spdx_license_data:, online: true, new_formula: true
        class Cask < Formula
          url "https://github.com/cask/cask/archive/v0.8.4.tar.gz"
          head "https://github.com/cask/cask.git", branch: "main"
          license "GPL-3.0-or-later"
        end
      RUBY

      fa.audit_license
      expect(fa.problems).to be_empty
    end

    it "checks online and verifies that a standard license array is in the same exempted license group " \
       "as what is indicated on its GitHub repo" do
      fa = formula_auditor "cask", <<~RUBY, spdx_license_data:, online: true, new_formula: true
        class Cask < Formula
          url "https://github.com/cask/cask/archive/v0.8.4.tar.gz"
          head "https://github.com/cask/cask.git", branch: "main"
          license any_of: ["GPL-3.0-or-later", "MIT"]
        end
      RUBY

      fa.audit_license
      expect(fa.problems).to be_empty
    end

    it "checks online and detects that a formula-specified license is not " \
       "the same as what is indicated on its GitHub repository" do
      formula_text = <<~RUBY
        class Cask < Formula
          url "https://github.com/cask/cask/archive/v0.8.4.tar.gz"
          head "https://github.com/cask/cask.git", branch: "main"
          license "0BSD"
        end
      RUBY
      fa = formula_auditor "cask", formula_text, spdx_license_data:,
                           online: true, core_tap: true, new_formula: true

      fa.audit_license
      expect(fa.problems.first[:message])
        .to eq 'Formula license ["0BSD"] does not match GitHub license ["GPL-3.0"].'
    end

    it "allows a formula-specified license that differs from its GitHub " \
       "repository for formulae on the mismatched license allowlist" do
      formula_text = <<~RUBY
        class Cask < Formula
          url "https://github.com/cask/cask/archive/v0.8.4.tar.gz"
          head "https://github.com/cask/cask.git", branch: "main"
          license "0BSD"
        end
      RUBY
      fa = formula_auditor "cask", formula_text, spdx_license_data:,
                           online: true, core_tap: true, new_formula: true,
                           tap_audit_exceptions: { permitted_formula_license_mismatches: ["cask"] }

      fa.audit_license
      expect(fa.problems).to be_empty
    end

    it "checks online and detects that an array of license does not contain " \
       "what is indicated on its GitHub repository" do
      formula_text = <<~RUBY
        class Cask < Formula
          url "https://github.com/cask/cask/archive/v0.8.4.tar.gz"
          head "https://github.com/cask/cask.git", branch: "main"
          license any_of: ["0BSD", "MIT"]
        end
      RUBY
      fa = formula_auditor "cask", formula_text, spdx_license_data:,
                           online: true, core_tap: true, new_formula: true

      fa.audit_license
      expect(fa.problems.first[:message]).to match "Formula license [\"0BSD\", \"MIT\"] " \
                                                   "does not match GitHub license [\"GPL-3.0\"]."
    end

    it "checks online and verifies that an array of license contains " \
       "what is indicated on its GitHub repository" do
      formula_text = <<~RUBY
        class Cask < Formula
          url "https://github.com/cask/cask/archive/v0.8.4.tar.gz"
          head "https://github.com/cask/cask.git", branch: "main"
          license any_of: ["0BSD", "GPL-3.0-only"]
        end
      RUBY
      fa = formula_auditor "cask", formula_text, spdx_license_data:,
                           online: true, core_tap: true, new_formula: true

      fa.audit_license
      expect(fa.problems).to be_empty
    end

    test_each([
      [true, [/\AFormula foo contains incompatible licenses: \["SSPL-1\.0", "JSON"\]\.$/]],
      [false, []],
    ]) do |core_tap, messages|
      it "audits licenses that homebrew/core does not accept when core_tap is #{core_tap}" do
        fa = formula_auditor("foo", <<~RUBY, core_tap:)
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tgz"
            license any_of: ["SSPL-1.0", "JSON", "MIT"]
          end
        RUBY

        fa.audit_license
        expect(fa.problems.map { |problem| problem[:message] }).to match(messages)
      end
    end
  end

  describe "#audit_relicensed_formulae" do
    test_each([
      ["1.0", "foo", ["foo was relicensed to a non-open-source license from version 1.0. " \
                      "It must not be upgraded to version 1.0 or newer."]],
      ["0.9", "foo", []],
      ["1.0", "bar", []],
    ]) do |version, relicensed_formula, messages|
      it "audits foo #{version} when #{relicensed_formula} was relicensed from version 1.0" do
        tap_audit_exceptions = { relicensed_formulae_versions: { relicensed_formula => "1.0" } }
        fa = formula_auditor("foo", <<~RUBY, core_tap: true, tap_audit_exceptions:)
          class Foo < Formula
            url "https://brew.sh/foo-#{version}.tgz"
          end
        RUBY

        fa.audit_relicensed_formulae
        expect(fa.problems.map { |problem| problem[:message] }).to eq(messages)
      end
    end
  end

  describe "#audit_node_modules" do
    let(:core_tap) { false }
    let(:fa) do
      formula_auditor("foo", <<~RUBY, core_tap:)
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          homepage "https://brew.sh"
        end
      RUBY
    end

    def reject_package = "@anthropic-ai/claude-agent-sdk"

    context "when core tap" do
      def audit_message = "uses #{reject_package} which has an incompatible license"

      let(:core_tap) { true }

      it "detects unacceptable npm packages" do
        ((fa.formula.libexec/"lib/node_modules")/reject_package).mkpath
        fa.audit_node_modules
        expect(fa.problems.first[:message]).to match audit_message
      end

      it "detects unacceptable npm packages in nested node_modules" do
        ((fa.formula.libexec/"lib/node_modules")/"foo/node_modules/bar/node_modules"/reject_package).mkpath
        fa.audit_node_modules
        expect(fa.problems.first[:message]).to match audit_message
      end

      it "detects unacceptable npm packages in .pnpm hoisted directory" do
        ((fa.formula.libexec/"lib/node_modules")/".pnpm/node_modules"/reject_package).mkpath
        fa.audit_node_modules
        expect(fa.problems.first[:message]).to match audit_message
      end

      it "detects unacceptable npm packages in node_modules elsewhere in libexec" do
        (fa.formula.libexec/"node_modules"/reject_package).mkpath
        fa.audit_node_modules
        expect(fa.problems.first[:message]).to match audit_message
      end

      it "skips audit when no node_modules" do
        fa.formula.libexec.mkpath
        fa.audit_node_modules
        expect(fa.problems).to be_empty
      end
    end

    context "when non-core tap" do
      it "skips audit" do
        ((fa.formula.libexec/"lib/node_modules")/reject_package).mkpath
        ((fa.formula.libexec/"lib/node_modules")/"foo/node_modules/bar/node_modules"/reject_package).mkpath
        ((fa.formula.libexec/"lib/node_modules")/".pnpm/node_modules"/reject_package).mkpath
        fa.audit_node_modules
        expect(fa.problems).to be_empty
      end
    end
  end

  describe "#audit_file" do
    specify "no issue" do
      fa = formula_auditor "foo", <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          homepage "https://brew.sh"
        end
      RUBY

      fa.audit_file
      expect(fa.problems).to be_empty
    end

    def audit_file_messages(formula)
      fa = described_class.new(formula)
      fa.audit_file
      fa.problems.map { |problem| problem[:message] }
    end

    context "with a versioned homebrew/core formula", :no_api do
      let(:versioned_formula) { formula("foo@1", url: "https://brew.sh/foo-1.0.tgz") }

      it "requires an unversioned formula to exist" do
        expect(audit_file_messages(versioned_formula)).to eq(["foo@1 is versioned but no foo formula exists"])
      end

      it "accepts an existing unversioned formula" do
        CoreTap.instance.new_formula_path("foo").write <<~RUBY
          class Foo < Formula
            url "https://brew.sh/foo-2.0.tgz"
          end
        RUBY

        expect(audit_file_messages(versioned_formula)).to be_empty
      end

      it "accepts an unversioned formula that was renamed" do
        allow(CoreTap.instance).to receive(:formula_renames).and_return({ "foo" => "bar" })

        expect(audit_file_messages(versioned_formula)).to be_empty
      end
    end

    context "with a formula that has other versions" do
      def formula_with_versions(versioned_names, aliases: [], **options)
        f = formula("foo", url: "https://brew.sh/foo-2.3.4.tgz", **options)
        versioned_formulae = versioned_names.map { |name| formula(name, url: "https://brew.sh/foo-1.0.tgz") }
        allow(f).to receive_messages(versioned_formulae:, aliases:)
        f
      end

      test_each([
        ["foo@1", "foo@2"],
        ["foo@2.2", "foo@2.3"],
      ]) do |versioned_name, alias_name|
        it "asks for a #{alias_name} alias when the oldest other version is #{versioned_name}" do
          expect(audit_file_messages(formula_with_versions(["foo@2.2", versioned_name].uniq))).to eq([<<~EOS])
            Formula has other versions so create a versioned alias:
              cd #{CoreTap.instance.alias_dir}
              ln -s ../Formula/foo.rb #{alias_name}
          EOS
        end
      end

      it "names the alias to create for a formula outside a tap" do
        f = formula_with_versions(["foo@1"], path: mktmpdir/"foo.rb")

        expect(audit_file_messages(f))
          .to eq(["Formula has other versions so create an alias named 'foo@2'."])
      end

      it "only accepts versioned aliases that match the formula's version" do
        f = formula_with_versions(
          ["foo@1"],
          aliases: ["foo@2", "foobar", "foobar@2.3", "foo@9", "foobar@9"],
          tap:     Tap.fetch("user/repo"),
        )

        expect(audit_file_messages(f)).to eq([<<~EOS])
          Formula has invalid versioned aliases:
            user/repo/foo@9
            user/repo/foobar@9
        EOS
      end
    end

    it "requires a homebrew/core formula to be at its expected path", :no_api do
      path = CoreTap.instance.path/"Formula/misplaced/foo.rb"
      f = formula("foo", path:, tap: CoreTap.instance, url: "https://brew.sh/foo-1.0.tgz")

      expect(audit_file_messages(f)).to eq([<<~EOS])
        Formula is in wrong path:
          Expected: #{CoreTap.instance.new_formula_path("foo")}
            Actual: #{path}
      EOS
    end
  end

  describe "#audit_style" do
    def style_auditor(**options)
      fa = formula_auditor "foo", <<~RUBY, **options
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
        end
      RUBY
      fa.audit_style
      fa
    end

    it "reports precomputed style offences with their location and correction status" do
      offense = Homebrew::Style::Offense.new(
        "message" => "Use `bin` instead of `prefix/\"bin\"`", "corrected" => true, "location" => { "line" => 3 },
      )

      expect(style_auditor(style_offenses: [offense]).problems)
        .to eq([{ message: offense.message, location: offense.location, corrected: true }])
    end

    it "reports nothing without precomputed style offences" do
      expect(style_auditor.problems).to be_empty
    end
  end

  describe "#audit_prefix_has_contents" do
    def prefix_auditor
      formula_auditor "foo", <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
        end
      RUBY
    end

    it "reports an installation that only contains metafiles" do
      fa = prefix_auditor
      fa.formula.prefix.mkpath
      touch fa.formula.prefix/"README.md"

      fa.audit_prefix_has_contents
      expect(fa.problems.first[:message]).to start_with("The installation seems to be empty.")
    end

    it "accepts an installation with files" do
      fa = prefix_auditor
      fa.formula.bin.mkpath
      touch fa.formula.bin/"foo"

      fa.audit_prefix_has_contents
      expect(fa.problems).to be_empty
    end

    it "skips formulae that are not installed" do
      fa = prefix_auditor

      fa.audit_prefix_has_contents
      expect(fa.problems).to be_empty
    end
  end

  describe "#audit_name" do
    specify "no issue" do
      fa = formula_auditor "foo", <<~RUBY, core_tap: true, strict: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          homepage "https://brew.sh"
        end
      RUBY

      fa.audit_name
      expect(fa.problems).to be_empty
    end

    specify "uppercase formula name" do
      fa = formula_auditor "Foo", <<~RUBY
        class Foo < Formula
          url "https://brew.sh/Foo-1.0.tgz"
          homepage "https://brew.sh"
        end
      RUBY

      fa.audit_name
      expect(fa.problems.first[:message]).to match "must not contain uppercase letters"
    end

    def strict_core_name_messages
      fa = formula_auditor "foo", <<~RUBY, core_tap: true, strict: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          homepage "https://brew.sh"
        end
      RUBY
      fa.audit_name
      fa.problems.map { |problem| problem[:message] }
    end

    it "reports a name that is an alias in homebrew/core", :no_api do
      allow(Formula).to receive(:aliases).and_return(["foo"])

      expect(strict_core_name_messages).to eq(["Formula name conflicts with existing aliases in homebrew/core."])
    end

    it "reports a name that is the old name of a homebrew/core formula", :no_api do
      allow(CoreTap.instance).to receive(:formula_renames).and_return({ "foo" => "bar" })

      expect(strict_core_name_messages).to eq(["'foo' is reserved as the old name of bar in homebrew/core."])
    end

    it "reports a name that is a cask token", :no_api do
      allow(CoreCaskTap.instance).to receive(:cask_tokens).and_return(["foo"])

      expect(strict_core_name_messages)
        .to eq(["Formula name conflicts with an existing Homebrew/cask cask's token."])
    end

    it "reports a name that another formula in homebrew/core already has", :no_api do
      allow(CoreCaskTap.instance).to receive(:cask_tokens).and_return(["bar"])
      allow(Formula).to receive(:core_names).and_return(["foo"])

      expect(strict_core_name_messages)
        .to eq(["Formula name conflicts with an existing formula in homebrew/core."])
    end
  end

  describe "#audit_synced_versions_formulae" do
    test_each([
      [[["baz", "qux"], ["foo", "bar"]], "2.0", ["Version of bar (2.0) should match version of foo (1.0)"]],
      [[["baz", "qux"], ["foo", "bar"]], "1.0", []],
      [[["baz", "qux"]], "2.0", []],
    ]) do |synced_versions_formulae, bar_version, messages|
      it "audits foo 1.0 against bar #{bar_version} with synced formulae #{synced_versions_formulae}" do
        tap = Tap.fetch("user/repo")
        allow(tap).to receive(:synced_versions_formulae).and_return(synced_versions_formulae)
        stub_formula_loader formula("bar", tap:, url: "https://brew.sh/bar-#{bar_version}.tgz"), "bar"
        fa = described_class.new(formula("foo", tap:, url: "https://brew.sh/foo-1.0.tgz"))

        fa.audit_synced_versions_formulae
        expect(fa.problems.map { |problem| problem[:message] }).to eq(messages)
      end
    end
  end

  describe "#audit_reverse_migration" do
    def reverse_migration_messages(tap_migrations, strict: true)
      allow(CoreTap.instance).to receive(:tap_migrations).and_return(tap_migrations)
      fa = described_class.new(formula("foo", url: "https://brew.sh/foo-1.0.tgz"), strict:)
      fa.audit_reverse_migration
      fa.problems.map { |problem| problem[:message] }
    end

    it "reports a homebrew/core formula that was migrated to another tap" do
      expect(reverse_migration_messages({ "foo" => "homebrew/cask" })).to eq([<<~EOS])
        foo seems to be listed in tap_migrations.json!
        Please remove foo from present tap & tap_migrations.json
        before submitting it to Homebrew/homebrew-core.
      EOS
    end

    it "accepts a formula that was not migrated" do
      expect(reverse_migration_messages({ "bar" => "homebrew/cask" })).to be_empty
    end

    it "only checks migrations in strict mode" do
      expect(reverse_migration_messages({ "foo" => "homebrew/cask" }, strict: false)).to be_empty
    end
  end

  describe "#audit_resource_name_matches_pypi_package_name_in_url" do
    it "reports a problem if the resource name does not match the python sdist name" do
      fa = formula_auditor "foo", <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          sha256 "abc123"
          homepage "https://brew.sh"

          resource "Something" do
            url "https://files.pythonhosted.org/packages/FooSomething-1.0.0.tar.gz"
            sha256 "def456"
          end
        end
      RUBY

      fa.audit_specs
      expect(fa.problems.first[:message])
        .to match("`resource` name should be 'FooSomething' to match the PyPI package name")
    end

    it "reports a problem if the resource name does not match the python wheel name" do
      fa = formula_auditor "foo", <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          sha256 "abc123"
          homepage "https://brew.sh"

          resource "Something" do
            url "https://files.pythonhosted.org/packages/FooSomething-1.0.0-py3-none-any.whl"
            sha256 "def456"
          end
        end
      RUBY

      fa.audit_specs
      expect(fa.problems.first[:message])
        .to match("`resource` name should be 'FooSomething' to match the PyPI package name")
    end
  end

  describe "#check_service_command" do
    specify "Not installed" do
      fa = formula_auditor "foo", <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          homepage "https://brew.sh"

          service do
            run []
          end
        end
      RUBY

      expect(fa.check_service_command(fa.formula)).to match nil
    end

    specify "No service" do
      fa = formula_auditor "foo", <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          homepage "https://brew.sh"
        end
      RUBY

      mkdir_p fa.formula.prefix
      expect(fa.check_service_command(fa.formula)).to match nil
    end

    specify "No command" do
      fa = formula_auditor "foo", <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          homepage "https://brew.sh"

          service do
            run []
          end
        end
      RUBY

      mkdir_p fa.formula.prefix
      expect(fa.check_service_command(fa.formula)).to match nil
    end

    specify "Invalid command" do
      fa = formula_auditor "foo", <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          homepage "https://brew.sh"

          service do
            run [HOMEBREW_PREFIX/"bin/something"]
          end
        end
      RUBY

      mkdir_p fa.formula.prefix
      expect(fa.check_service_command(fa.formula)).to match "Service command does not exist"
    end
  end

  describe "#audit_github_repository" do
    specify "#audit_github_repository when HOMEBREW_NO_GITHUB_API is set" do
      ENV["HOMEBREW_NO_GITHUB_API"] = "1"

      fa = formula_auditor "foo", <<~RUBY, strict: true, online: true
        class Foo < Formula
          homepage "https://github.com/example/example"
          url "https://brew.sh/foo-1.0.tgz"
        end
      RUBY

      fa.audit_github_repository
      expect(fa.problems).to be_empty
    end

    test_each([
      [{ self_submission_for_repo_owner?: true, commit_email_domain_match: nil }, true],
      [{ self_submission_for_repo_owner?: false, commit_email_domain_match: [:homepage, "example.com"] }, true],
      [{ self_submission_for_repo_owner?: false, commit_email_domain_match: nil }, false],
    ]) do |submission_signals, self_submission|
      it "checks notability with self_submission: #{self_submission} given #{submission_signals}" do
        allow(SharedAudits).to receive_messages(submission_signals)
        expect(SharedAudits).to receive(:github).with("example", "example", self_submission:)

        repository_auditor("https://github.com/example/example", new_formula: true).audit_github_repository
      end
    end
  end

  describe "#audit_github_repository_archived" do
    specify "#audit_github_repository_archived when HOMEBREW_NO_GITHUB_API is set" do
      fa = formula_auditor "foo", <<~RUBY, strict: true, online: true
        class Foo < Formula
          homepage "https://github.com/example/example"
          url "https://brew.sh/foo-1.0.tgz"
        end
      RUBY

      fa.audit_github_repository_archived
      expect(fa.problems).to be_empty
    end
  end

  describe "#audit_gitlab_repository" do
    specify "#audit_gitlab_repository for stars, forks and creation date" do
      fa = formula_auditor "foo", <<~RUBY, strict: true, online: true
        class Foo < Formula
          homepage "https://gitlab.com/libtiff/libtiff"
          url "https://brew.sh/foo-1.0.tgz"
        end
      RUBY

      fa.audit_gitlab_repository
      expect(fa.problems).to be_empty
    end
  end

  describe "#audit_gitlab_repository_archived" do
    specify "#audit gitlab repository for archived status" do
      fa = formula_auditor "foo", <<~RUBY, strict: true, online: true
        class Foo < Formula
          homepage "https://gitlab.com/libtiff/libtiff"
          url "https://brew.sh/foo-1.0.tgz"
        end
      RUBY

      fa.audit_gitlab_repository_archived
      expect(fa.problems).to be_empty
    end
  end

  describe "#audit_bitbucket_repository" do
    specify "#audit_bitbucket_repository for stars, forks and creation date" do
      fa = formula_auditor "foo", <<~RUBY, strict: true, online: true
        class Foo < Formula
          homepage "https://bitbucket.com/libtiff/libtiff"
          url "https://brew.sh/foo-1.0.tgz"
        end
      RUBY

      fa.audit_bitbucket_repository
      expect(fa.problems).to be_empty
    end
  end

  def repository_auditor(homepage, stanza: "", **options)
    formula_auditor "foo", <<~RUBY, { core_tap: true, online: true }.merge(options)
      class Foo < Formula
        homepage "#{homepage}"
        url "https://brew.sh/foo-1.0.tgz"
        #{stanza}
      end
    RUBY
  end

  test_each([
    [:audit_github_repository_archived, :github_repo_data, "https://github.com/example/example",
     { "archived" => true }, "GitHub repository is archived"],
    [:audit_gitlab_repository_archived, :gitlab_repo_data, "https://gitlab.com/example/example",
     { "archived" => true }, "GitLab repository is archived"],
    [:audit_forgejo_repository_archived, :forgejo_repo_data, "https://codeberg.org/example/example",
     { "archived" => true, "archived_at" => "2024-01-01" }, "Forgejo repository is archived since 2024-01-01"],
  ]) do |audit, repo_data, homepage, archived_metadata, message|
    describe "##{audit}" do
      it "reports an archived repository" do
        allow(SharedAudits).to receive(repo_data).with("example", "example").and_return(archived_metadata)
        fa = repository_auditor(homepage)

        fa.public_send(audit)
        expect(fa.problems.map { |problem| problem[:message] }).to eq([message])
      end

      it "accepts a repository that is not archived" do
        allow(SharedAudits).to receive(repo_data).and_return({ "archived" => false })
        fa = repository_auditor(homepage)

        fa.public_send(audit)
        expect(fa.problems).to be_empty
      end

      it "accepts a repository without metadata" do
        allow(SharedAudits).to receive(repo_data).and_return(nil)
        fa = repository_auditor(homepage)

        fa.public_send(audit)
        expect(fa.problems).to be_empty
      end

      it "does not look up the repository of a deprecated formula" do
        expect(SharedAudits).not_to receive(repo_data)

        repository_auditor(homepage, stanza: 'deprecate! date: "2020-01-01", because: :unmaintained')
          .public_send(audit)
      end
    end
  end

  test_each([
    [:audit_github_repository, :github, "https://github.com/example/example"],
    [:audit_gitlab_repository, :gitlab, "https://gitlab.com/example/example"],
    [:audit_bitbucket_repository, :bitbucket, "https://bitbucket.org/example/example"],
    [:audit_forgejo_repository, :forgejo, "https://codeberg.org/example/example"],
  ]) do |audit, service, homepage|
    describe "##{audit}" do
      before do
        allow(SharedAudits).to receive_messages(self_submission_for_repo_owner?: false,
                                                commit_email_domain_match:       nil)
      end

      it "reports the notability problem of a new formula's repository" do
        allow(SharedAudits).to receive(service).with("example", "example", self_submission: false)
                                               .and_return("Repository not notable enough")
        fa = repository_auditor(homepage, new_formula: true)

        fa.public_send(audit)
        expect(fa.new_formula_problems.map { |problem| problem[:message] }).to eq(["Repository not notable enough"])
      end

      it "accepts a notable repository" do
        allow(SharedAudits).to receive(service).and_return(nil)
        fa = repository_auditor(homepage, new_formula: true)

        fa.public_send(audit)
        expect(fa.new_formula_problems).to be_empty
      end

      it "does not check the repository of an existing formula" do
        expect(SharedAudits).not_to receive(service)

        repository_auditor(homepage).public_send(audit)
      end
    end
  end

  describe "#audit_wayback_url" do
    def wayback_messages(stanza: "", **options)
      fa = formula_auditor "foo", <<~RUBY, { core_tap: true }.merge(options)
        class Foo < Formula
          homepage "https://web.archive.org/web/2020/https://brew.sh"
          url "https://web.archive.org/web/2020/https://brew.sh/foo-1.0.tgz"
          head "https://web.archive.org/web/2020/https://brew.sh/foo.git", branch: "main"
          #{stanza}
        end
      RUBY
      fa.audit_wayback_url
      fa.problems.map { |problem| problem[:message] }
    end

    it "reports Wayback Machine URLs in homebrew/core" do
      prefix = "Formula with an Internet Archive Wayback Machine"

      expect(wayback_messages).to eq([
        "#{prefix} `url` should be deprecated with `:repo_removed`",
        "#{prefix} `homepage` should find an alternative `homepage` or be deprecated.",
        "Remove Internet Archive Wayback Machine `head` URL",
      ])
    end

    test_each([
      ["of a deprecated formula", { stanza: 'deprecate! date: "2020-01-01", because: :repo_removed' }],
      ["outside homebrew/core", { core_tap: false }],
    ]) do |condition, options|
      it "accepts Wayback Machine URLs #{condition}" do
        expect(wayback_messages(**options)).to be_empty
      end
    end

    it "accepts other URLs" do
      fa = formula_auditor "foo", <<~RUBY, core_tap: true
        class Foo < Formula
          homepage "https://brew.sh"
          url "https://brew.sh/foo-1.0.tgz"
          head "https://brew.sh/foo.git", branch: "main"
        end
      RUBY

      fa.audit_wayback_url
      expect(fa.problems).to be_empty
    end
  end

  describe "#audit_specs" do
    def livecheck_throttle = "livecheck do\n    throttle 10\n  end"
    let(:livecheck_throttle_days) { "livecheck do\n    throttle days: 1\n  end" }
    let(:versioned_head_spec_list) { { versioned_head_spec_allowlist: ["foo"] } }

    it "doesn't allow to miss a checksum" do
      fa = formula_auditor "foo", <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
        end
      RUBY

      fa.audit_specs
      expect(fa.problems.first[:message]).to match "Checksum is missing"
    end

    it "allows to miss a checksum for git strategy" do
      fa = formula_auditor "foo", <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo.git", tag: "1.0", revision: "f5e00e485e7aa4c5baa20355b27e3b84a6912790"
        end
      RUBY

      fa.audit_specs
      expect(fa.problems).to be_empty
    end

    test_each(%w[svn cvs hg fossil]) do |strategy|
      it "rejects stable #{strategy} sources in official taps" do
        fa = formula_auditor "foo", <<~RUBY, core_tap: true, only: ["checksum"]
          class Foo < Formula
            url "#{strategy}://brew.sh/foo", revision: "1234"
            version "1.0"
            sha256 "#{TEST_SHA256}"
          end
        RUBY

        fa.audit_specs
        expect(fa.problems.map { |problem| problem[:message] })
          .to include("Stable: Use a checksummed archive or a Git commit.")
      end
    end

    it "checks stable sources in official taps other than core" do
      fa = formula_auditor "foo", <<~RUBY
        class Foo < Formula
          url "svn://brew.sh/foo", revision: "1234"
          version "1.0"
        end
      RUBY
      allow(fa.formula).to receive(:tap).and_return(Tap.fetch("homebrew/test"))

      fa.audit_specs
      expect(fa.problems.map { |problem| problem[:message] })
        .to include("Stable: Use a checksummed archive or a Git commit.")
    end

    it "checks nested resources in official taps" do
      fa = formula_auditor "foo", <<~RUBY, core_tap: true, only: ["checksum"]
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          sha256 "#{TEST_SHA256}"
          resource "bar" do
            url "svn://brew.sh/bar", revision: "1234"
            version "1.0"
          end
          head do
            url "svn://brew.sh/foo"
            resource "baz" do
              url "hg://brew.sh/baz", revision: "1234"
              version "1.0"
            end
          end
        end
      RUBY

      fa.audit_specs
      expect(fa.problems.map { |problem| problem[:message] }).to contain_exactly(
        'Stable resource "bar": Use a checksummed archive or a Git commit.',
        'HEAD resource "bar": Use a checksummed archive or a Git commit.',
        'HEAD resource "baz": Use a checksummed archive or a Git commit.',
      )
    end

    it "continues to allow SVN in unofficial taps" do
      fa = formula_auditor "foo", <<~RUBY
        class Foo < Formula
          url "svn://brew.sh/foo", revision: "1234"
          version "1.0"
        end
      RUBY
      allow(fa.formula).to receive(:tap).and_return(Tap.fetch("test/tap"))

      fa.audit_specs
      expect(fa.problems).to be_empty
    end

    it "allows to miss a checksum for HEAD" do
      fa = formula_auditor "foo", <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          sha256 "31cccfc6630528db1c8e3a06f6decf2a370060b982841cfab2b8677400a5092e"
          head "https://brew.sh/foo.tgz"
        end
      RUBY

      fa.audit_specs
      expect(fa.problems).to be_empty
    end

    it "requires checksums for versioned resources in HEAD builds" do
      fa = formula_auditor "foo", <<~RUBY
        class Foo < Formula
          head do
            url "https://brew.sh/foo.git"
            resource "bar" do
              url "https://brew.sh/bar-1.0.tar.gz"
            end
          end
        end
      RUBY

      fa.audit_specs
      expect(fa.problems.map { |problem| problem[:message] })
        .to include('HEAD resource "bar": Checksum is missing')
    end

    it "requires checksums for formula and resource patches in third-party taps" do
      fa = formula_auditor "foo", <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          sha256 "#{TEST_SHA256}"
          patch do
            url "https://brew.sh/foo.diff"
          end
          resource "bar" do
            url "https://brew.sh/bar-1.0.tgz"
            sha256 "#{TEST_SHA256}"
            patch do
              url "https://brew.sh/bar.diff"
            end
          end
        end
      RUBY

      fa.audit_specs
      expect(fa.problems.map { |problem| problem[:message] }).to contain_exactly(
        "Stable patch: Checksum is missing", "Stable patch: Checksum is missing"
      )
    end

    test_each([
      [{ core_tap: true }, nil, 2],
      [{}, nil, 2],
      [{}, "abc1234", 2],
      [{}, "a" * 40, 0],
      [{ only: ["download_strategy"] }, nil, 2],
      [{ except: ["checksum"] }, nil, 2],
      [{ only: ["checksum"] }, nil, 0],
      [{ except: ["download_strategy"] }, nil, 0],
    ]) do |options, revision, problem_count|
      it "audits formula and resource Git patches with #{options} and revision #{revision.inspect}" do
        fa = formula_auditor "foo", <<~RUBY, options
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tgz"
            sha256 "#{TEST_SHA256}"
            patch do
              url "https://brew.sh/foo-patches", using: :git, revision: #{revision.inspect}
            end
            resource "bar" do
              url "https://brew.sh/bar-1.0.tgz"
              sha256 "#{TEST_SHA256}"
              patch do
                url "https://brew.sh/bar-patches", using: :git, revision: #{revision.inspect}
              end
            end
          end
        RUBY

        fa.audit_specs
        expect(fa.problems.map { |problem| problem[:message] })
          .to eq(Array.new(problem_count, "Stable patch: Git should specify a full commit hash in `revision:`."))
      end
    end

    it "requires full Git revisions for stable third-party downloads" do
      fa = formula_auditor "foo", <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo.git", revision: "abc1234"
          version "1.0"
        end
      RUBY

      fa.audit_specs
      expect(fa.problems.map { |problem| problem[:message] })
        .to include("Stable: Git should specify a full commit hash in `revision:`.")
    end

    it "accepts a curl dependency with a working HTTP mirror" do
      sha256 = "31cccfc6630528db1c8e3a06f6decf2a370060b982841cfab2b8677400a5092e"
      mirror_url = "http://brew.sh/mirror/foo-1.0.tgz"
      allow(Homebrew::ResourceAuditor).to receive(:curl_deps).and_return(["foo"])
      fa = formula_auditor "foo", <<~RUBY, online: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          mirror "#{mirror_url}"
          sha256 "#{sha256}"
        end
      RUBY
      allow_any_instance_of(Homebrew::ResourceAuditor).to receive(:curl_http_content_headers_and_checksum)
        .and_return(status_code: "200", final_url: nil, file_hash: sha256)

      fa.audit_specs
      expect(fa.problems).to be_empty
    end

    it "accepts a curl dependency whose HTTP mirror redirects to a relative path" do
      sha256 = "31cccfc6630528db1c8e3a06f6decf2a370060b982841cfab2b8677400a5092e"
      allow(Homebrew::ResourceAuditor).to receive(:curl_deps).and_return(["foo"])
      fa = formula_auditor "foo", <<~RUBY, online: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          mirror "http://brew.sh/mirror/foo-1.0.tgz"
          sha256 "#{sha256}"
        end
      RUBY
      allow_any_instance_of(Homebrew::ResourceAuditor).to receive(:curl_http_content_headers_and_checksum)
        .and_return(status_code: "200", final_url: "/mirror/foo-1.0.tgz", file_hash: sha256)

      fa.audit_specs
      expect(fa.problems).to be_empty
    end

    it "reports a curl dependency whose HTTP mirror serves the wrong checksum" do
      mirror_url = "http://brew.sh/mirror/foo-1.0.tgz"
      allow(Homebrew::ResourceAuditor).to receive(:curl_deps).and_return(["foo"])
      fa = formula_auditor "foo", <<~RUBY, online: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          mirror "#{mirror_url}"
          sha256 "31cccfc6630528db1c8e3a06f6decf2a370060b982841cfab2b8677400a5092e"
        end
      RUBY
      allow_any_instance_of(Homebrew::ResourceAuditor).to receive(:curl_http_content_headers_and_checksum)
        .and_return(status_code: "200", final_url: mirror_url, file_hash: "deadbeef")

      fa.audit_specs
      expect(fa.problems).to include(
        a_hash_including(message: a_string_including("must have a working HTTP mirror")),
      )
    end

    it "reports a curl dependency whose HTTP mirror is unreachable" do
      mirror_url = "http://brew.sh/mirror/foo-1.0.tgz"
      allow(Homebrew::ResourceAuditor).to receive(:curl_deps).and_return(["foo"])
      fa = formula_auditor "foo", <<~RUBY, online: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          mirror "#{mirror_url}"
          sha256 "31cccfc6630528db1c8e3a06f6decf2a370060b982841cfab2b8677400a5092e"
        end
      RUBY
      allow_any_instance_of(Homebrew::ResourceAuditor).to receive(:curl_http_content_headers_and_checksum)
        .and_return(status_code: nil, final_url: nil, file_hash: nil)

      fa.audit_specs
      expect(fa.problems).to include(
        a_hash_including(message: a_string_including("must have a working HTTP mirror")),
      )
    end

    it "reports a curl dependency whose HTTP mirror redirects to HTTPS" do
      sha256 = "31cccfc6630528db1c8e3a06f6decf2a370060b982841cfab2b8677400a5092e"
      allow(Homebrew::ResourceAuditor).to receive(:curl_deps).and_return(["foo"])
      fa = formula_auditor "foo", <<~RUBY, online: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          mirror "http://brew.sh/mirror/foo-1.0.tgz"
          sha256 "#{sha256}"
        end
      RUBY
      allow_any_instance_of(Homebrew::ResourceAuditor).to receive(:curl_http_content_headers_and_checksum)
        .and_return(status_code: "200", final_url: "https://brew.sh/mirror/foo-1.0.tgz", file_hash: sha256)

      fa.audit_specs
      expect(fa.problems).to include(
        a_hash_including(message: a_string_including("must have a working HTTP mirror")),
      )
    end

    it "passes only HTTP request options when checking a HEAD URL with a branch" do
      head_url = "https://github.com/Homebrew/brew"
      fa = formula_auditor "foo", <<~RUBY, online: true, only: ["urls"]
        class Foo < Formula
          head "#{head_url}", branch: "main", header: "Accept: text/html"
        end
      RUBY
      allow(Homebrew::ResourceAuditor).to receive(:curl_deps).and_return([])
      expect_any_instance_of(Homebrew::ResourceAuditor).to receive(:curl_check_http_content)
        .with(head_url, "source URL", hash_including(specs: { header: "Accept: text/html" }))

      fa.audit_specs
    end

    it "requires `branch:` to be specified for Git head URLs", :aggregate_failures do
      head_url = "https://github.com/Homebrew/homebrew-test-bot.git"
      fa = formula_auditor "foo", <<~RUBY, online: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          sha256 "31cccfc6630528db1c8e3a06f6decf2a370060b982841cfab2b8677400a5092e"
          head "#{head_url}"
        end
      RUBY
      allow(Utils::Git).to receive(:remote_exists?).and_return(true)
      allow(Utils).to receive(:popen_read).and_call_original
      expect(Utils).to receive(:popen_read)
        .with("git", "ls-remote", "--symref", "--end-of-options", head_url, "HEAD")
        .and_return("ref: refs/heads/main\tHEAD\n")

      fa.audit_specs
      # This is `.last` because the first problem is the unreachable stable URL.
      expect(fa.problems.last[:message]).to match("Git `head` URL must specify a branch name")
    end

    it "suggests a detected default branch for Git head URLs" do
      head_url = "https://github.com/Homebrew/homebrew-test-bot.git"
      fa = formula_auditor "foo", <<~RUBY, online: true, core_tap: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          sha256 "31cccfc6630528db1c8e3a06f6decf2a370060b982841cfab2b8677400a5092e"
          head "#{head_url}", branch: "master"
        end
      RUBY
      allow(Utils::Git).to receive(:remote_exists?).and_return(true)
      allow(Utils).to receive(:popen_read).and_call_original
      allow(Utils).to receive(:popen_read)
        .with("git", "ls-remote", "--symref", "--end-of-options", head_url, "HEAD")
        .and_return("ref: refs/heads/main\tHEAD\n")

      message = "To use a non-default HEAD branch, add the formula to `head_non_default_branch_allowlist.json`."
      fa.audit_specs
      # This is `.last` because the first problem is the unreachable stable URL.
      expect(fa.problems.last[:message]).to match(message)
    end

    it "can specify a non-default branch without an allowlist if not in a core tap" do
      head_url = "https://github.com/Homebrew/homebrew-test-bot.git"
      fa = formula_auditor "foo", <<~RUBY, online: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          sha256 "31cccfc6630528db1c8e3a06f6decf2a370060b982841cfab2b8677400a5092e"
          head "#{head_url}", branch: "master"
        end
      RUBY
      allow(Utils::Git).to receive(:remote_exists?).and_return(true)
      allow(Utils).to receive(:popen_read).and_call_original
      allow(Utils).to receive(:popen_read)
        .with("git", "ls-remote", "--symref", "--end-of-options", head_url, "HEAD")
        .and_return("ref: refs/heads/main\tHEAD\n")

      fa.audit_specs
      expect(fa.problems).not_to include(a_hash_including(message: a_string_including("non-default HEAD branch")))
    end

    it "ignores `branch:` for non-Git head URLs" do
      fa = formula_auditor "foo", <<~RUBY, online: true, core_tap: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          sha256 "31cccfc6630528db1c8e3a06f6decf2a370060b982841cfab2b8677400a5092e"
          head "https://brew.sh/foo.tgz", branch: "develop"
        end
      RUBY
      allow(Utils::Git).to receive(:remote_exists?).and_return(true)

      fa.audit_specs
      expect(fa.problems).not_to include(a_hash_including(message: a_string_including("non-default HEAD branch")))
    end

    it "ignores `branch:` for `resource` URLs" do
      fa = formula_auditor "foo", <<~RUBY, online: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          sha256 "31cccfc6630528db1c8e3a06f6decf2a370060b982841cfab2b8677400a5092e"

          head do
            url "https://brew.sh/foo.tgz"

            resource "bar" do
              url "https://brew.sh/bar.git"
            end
          end
        end
      RUBY
      allow(Utils::Git).to receive(:remote_exists?).and_return(true)

      fa.audit_specs
      expect(fa.problems).not_to include(a_hash_including(message: a_string_including("must specify a branch name")))
    end

    it "allows versions with no throttle rate" do
      fa = formula_auditor "bar", <<~RUBY, core_tap: true
        class Bar < Formula
          url "https://brew.sh/foo-1.0.1.tgz"
          sha256 "31cccfc6630528db1c8e3a06f6decf2a370060b982841cfab2b8677400a5092e"
        end
      RUBY

      fa.audit_specs
      expect(fa.problems).to be_empty
    end

    it "allows major/minor versions with throttle rate" do
      fa = formula_auditor "foo", <<~RUBY, core_tap: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.0.tgz"
          sha256 "31cccfc6630528db1c8e3a06f6decf2a370060b982841cfab2b8677400a5092e"
          #{livecheck_throttle}
        end
      RUBY

      fa.audit_specs
      expect(fa.problems).to be_empty
    end

    it "allows patch versions to be multiples of the throttle rate" do
      fa = formula_auditor "foo", <<~RUBY, core_tap: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.10.tgz"
          sha256 "31cccfc6630528db1c8e3a06f6decf2a370060b982841cfab2b8677400a5092e"
          #{livecheck_throttle}
        end
      RUBY

      fa.audit_specs
      expect(fa.problems).to be_empty
    end

    it "doesn't allow patch versions that aren't multiples of the throttle rate" do
      fa = formula_auditor "foo", <<~RUBY, core_tap: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.1.tgz"
          sha256 "31cccfc6630528db1c8e3a06f6decf2a370060b982841cfab2b8677400a5092e"
          #{livecheck_throttle}
        end
      RUBY

      fa.audit_specs
      expect(fa.problems.first[:message]).to match "Should only be updated every 10 releases on multiples of 10"
    end

    it "allows throttle with only days when throttle interval has elapsed" do
      fa = formula_auditor "foo", <<~RUBY, core_tap: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.1.tgz"
          sha256 "31cccfc6630528db1c8e3a06f6decf2a370060b982841cfab2b8677400a5092e"
          #{livecheck_throttle_days}
        end
      RUBY

      allow(Homebrew::Livecheck).to receive(:throttle_interval_elapsed?).and_return(true)

      fa.audit_specs
      expect(fa.problems).to be_empty
    end

    it "allows throttle with only days when throttle interval has not elapsed" do
      fa = formula_auditor "foo", <<~RUBY, core_tap: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.1.tgz"
          sha256 "31cccfc6630528db1c8e3a06f6decf2a370060b982841cfab2b8677400a5092e"
          #{livecheck_throttle_days}
        end
      RUBY

      allow(Homebrew::Livecheck).to receive(:throttle_interval_elapsed?).and_return(false)

      fa.audit_specs
      expect(fa.problems).to be_empty
    end

    it "allows non-versioned formulae to have a `HEAD` spec" do
      fa = formula_auditor "bar", <<~RUBY, core_tap: true, tap_audit_exceptions: versioned_head_spec_list
        class Bar < Formula
          url "https://brew.sh/foo-1.0.tgz"
          sha256 "31cccfc6630528db1c8e3a06f6decf2a370060b982841cfab2b8677400a5092e"
          head "https://brew.sh/foo.git", branch: "develop"
        end
      RUBY

      fa.audit_specs
      expect(fa.problems).to be_empty
    end

    it "doesn't allow versioned formulae to have a `HEAD` spec" do
      fa = formula_auditor "bar@1", <<~RUBY, core_tap: true, tap_audit_exceptions: versioned_head_spec_list
        class BarAT1 < Formula
          url "https://brew.sh/foo-1.0.tgz"
          sha256 "31cccfc6630528db1c8e3a06f6decf2a370060b982841cfab2b8677400a5092e"
          head "https://brew.sh/foo.git", branch: "develop"
        end
      RUBY

      fa.audit_specs
      expect(fa.problems.first[:message]).to match "Versioned formulae should not have a `head` spec"
    end

    it "allows versioned formulae on the allowlist to have a `HEAD` spec" do
      fa = formula_auditor "foo", <<~RUBY, core_tap: true, tap_audit_exceptions: versioned_head_spec_list
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          sha256 "31cccfc6630528db1c8e3a06f6decf2a370060b982841cfab2b8677400a5092e"
          head "https://brew.sh/foo.git", branch: "develop"
        end
      RUBY

      fa.audit_specs
      expect(fa.problems).to be_empty
    end

    def stable_url_messages(url, **options)
      fa = formula_auditor "foo", <<~RUBY, { core_tap: true, only: ["specs"] }.merge(options)
        class Foo < Formula
          url "#{url}"
          sha256 "#{TEST_SHA256}"
        end
      RUBY
      yield fa if block_given?
      fa.audit_specs
      fa.problems.map { |problem| problem[:message] }
    end

    it "doesn't allow stable versions to begin with `HEAD`" do
      fa = formula_auditor "foo", <<~RUBY, core_tap: true, only: ["specs"]
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          version "HEAD-1.0"
          sha256 "#{TEST_SHA256}"
        end
      RUBY

      fa.audit_specs
      expect(fa.problems.map { |problem| problem[:message] })
        .to eq(["Stable: non-HEAD version (HEAD-1.0) should not begin with `HEAD`"])
    end

    test_each([
      [{}, ["Stable: version URLs should not contain `beta`"]],
      [{ unstable_allowlist: { "foo" => "1.0-beta" } }, []],
      [{ unstable_devel_allowlist: { "foo" => "1.0-beta" } }, []],
    ]) do |tap_audit_exceptions, messages|
      it "audits an unstable version in the stable URL with audit exceptions #{tap_audit_exceptions}" do
        expect(stable_url_messages("https://brew.sh/foo-1.0-beta1.tgz", tap_audit_exceptions:)).to eq(messages)
      end
    end

    test_each([
      ["1.3.0", {}, ["Stable: version (1.3.0) is a development release"]],
      ["1.2.0", {}, []],
      ["0.3.0", {}, []],
      ["41.1", {}, []],
      ["1.3.0", { gnome_devel_allowlist: { "foo" => "1.2" } }, ["Stable: version (1.3.0) is a development release"]],
      ["1.3.0", { gnome_devel_allowlist: { "foo" => "1.3" } }, []],
      ["1.3.0", { gnome_devel_allowlist: { "foo" => "all" } }, []],
    ]) do |version, tap_audit_exceptions, messages|
      it "audits GNOME version #{version} with audit exceptions #{tap_audit_exceptions}" do
        url = "https://download.gnome.org/sources/foo/foo-#{version}.tar.xz"

        expect(stable_url_messages(url, tap_audit_exceptions:)).to eq(messages)
      end
    end

    test_each([
      ["9.17.1", ["Stable: version (9.17.1) is a development release"]],
      ["9.18.1", []],
    ]) do |version, messages|
      it "audits ISC BIND version #{version}" do
        expect(stable_url_messages("https://downloads.isc.org/isc/bind9/#{version}/bind-#{version}.tar.xz"))
          .to eq(messages)
      end
    end

    test_each([
      ["GitLab", "https://gitlab.com/foo/bar/-/archive/v1.0/bar-v1.0.tar.gz", :gitlab_release, "v1.0"],
      ["GitLab", "https://gitlab.com/foo/bar/-/raw/main/bar-1.0.tar.gz", :gitlab_release, "1.0"],
      ["GitHub", "https://github.com/foo/bar/archive/refs/tags/v1.0.tar.gz", :github_release, "v1.0"],
      ["Codeberg", "https://codeberg.org/foo/bar/archive/v1.0.tar.gz", :forgejo_release, "v1.0"],
    ]) do |forge, url, release_audit, tag|
      it "reports the problem with #{forge} release #{tag} of #{url}" do
        release_problem = "#{tag} is a #{forge} pre-release."
        messages = stable_url_messages(url, online: true) do |fa|
          allow(SharedAudits).to receive(release_audit).with("foo", "bar", tag, formula: fa.formula)
                                                       .and_return(release_problem)
        end

        expect(messages).to eq([release_problem])
      end
    end

    it "accepts a stable release without a problem" do
      url = "https://github.com/foo/bar/archive/refs/tags/v1.0.tar.gz"
      messages = stable_url_messages(url, online: true) do
        allow(SharedAudits).to receive(:github_release).and_return(nil)
      end

      expect(messages).to be_empty
    end

    test_each([
      ["https://github.com/foo/bar/raw/main/bar-1.0.tar.gz", :github_release],
      ["https://codeberg.org/foo/bar/raw/branch/main/bar-1.0.tar.gz", :forgejo_release],
    ]) do |url, release_audit|
      it "does not look for a release of #{url}, which has no tag" do
        expect(SharedAudits).not_to receive(release_audit)

        stable_url_messages(url, online: true)
      end
    end

    test_each([
      ["master", []],
      ["develop",
       ["HEAD: To use a non-default HEAD branch, add the formula to `head_non_default_branch_allowlist.json`."]],
    ]) do |allowed_branch, messages|
      it "audits a non-default head branch when #{allowed_branch} is on the allowlist" do
        head_url = "https://github.com/Homebrew/homebrew-test-bot.git"
        options = { online: true, core_tap: true, only: ["head_branch"],
                    tap_audit_exceptions: { head_non_default_branch_allowlist: { "foo" => allowed_branch } } }
        fa = formula_auditor "foo", <<~RUBY, options
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tgz"
            sha256 "#{TEST_SHA256}"
            head "#{head_url}", branch: "master"
          end
        RUBY
        allow(Utils::Git).to receive(:remote_exists?).and_return(true)
        allow(Utils).to receive(:popen_read)
          .with("git", "ls-remote", "--symref", "--end-of-options", head_url, "HEAD")
          .and_return("ref: refs/heads/main\tHEAD\n")

        fa.audit_specs
        expect(fa.problems.map { |problem| problem[:message] }).to eq(messages)
      end
    end

    test_each([
      [true, ["Formulae should not require patches to build. " \
              "Patches should be submitted and accepted upstream first."]],
      [false, []],
    ]) do |new_formula, messages|
      it "audits the patches of a homebrew/core formula when new_formula is #{new_formula}" do
        fa = formula_auditor("foo", <<~RUBY, core_tap: true, only: ["specs"], new_formula:)
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tgz"
            sha256 "#{TEST_SHA256}"
            patch do
              url "https://brew.sh/foo.diff"
              sha256 "#{TEST_SHA256}"
            end
          end
        RUBY

        fa.audit_specs
        expect(fa.new_formula_problems.map { |problem| problem[:message] }).to eq(messages)
      end
    end
  end

  it "reports an unavailable dependency by name" do
    auditor = formula_auditor("foo", test_formula_source(name: "foo"))
    dependency = Dependency.new("missing")
    allow(dependency).to receive(:to_formula).and_raise(FormulaUnavailableError, "missing")

    auditor.check_dependency(dependency, auditor.formula.stable)
    expect(auditor.problems.map { |problem| problem[:message] }).to include("Can't find dependency 'missing'.")
  end

  describe "#check_dependency", :no_api do
    def dependency_messages(dependency, **options)
      auditor = formula_auditor("foo", test_formula_source(name: "foo"), options)
      auditor.check_dependency(dependency, auditor.formula.stable)
      auditor.problems.map { |problem| problem[:message] }
    end

    def dependency_on(formula, name = formula.name)
      dependency = Dependency.new(name)
      allow(dependency).to receive(:to_formula).and_return(formula)
      dependency
    end

    it "ignores a dependency in a tap that is not installed" do
      expect(dependency_messages(Dependency.new("user/repo/missing"))).to be_empty
    end

    it "reports a dependency that several taps provide" do
      dependency = Dependency.new("bar")
      allow(dependency).to receive(:to_formula).and_raise(TapFormulaAmbiguityError.new("bar", []))

      expect(dependency_messages(dependency)).to eq(["Ambiguous dependency 'bar'."])
    end

    it "reports a dependency declared by its old name" do
      bar = formula("bar", url: "https://brew.sh/bar-1.0.tgz")
      allow(bar).to receive(:oldnames).and_return(["oldbar"])

      expect(dependency_messages(dependency_on(bar, "oldbar")))
        .to eq(["Dependency 'oldbar' was renamed; use new name 'bar'."])
    end

    it "reports a homebrew/core dependency that is not in any tap" do
      bar = formula("bar", path: mktmpdir/"bar.rb", url: "https://brew.sh/bar-1.0.tgz")

      expect(dependency_messages(dependency_on(bar), core_tap: true))
        .to include("Dependency 'bar' does not exist in any tap.\n")
    end

    it "reports a homebrew/core dependency in another tap" do
      bar = formula("bar", tap: Tap.fetch("user/repo"), url: "https://brew.sh/bar-1.0.tgz")

      expect(dependency_messages(dependency_on(bar), core_tap: true)).to include(<<~EOS)
        Dependency 'bar' is not in homebrew/core. Formulae in homebrew/core
        should not have dependencies in external taps.
      EOS
    end

    it "reports a deprecated homebrew/core dependency of a formula that is not deprecated" do
      bar = formula("bar") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/bar-1.0.tgz"
        deprecate! date: "2020-01-01", because: :unmaintained
      end

      expect(dependency_messages(dependency_on(bar), core_tap: true)).to include(<<~EOS)
        Dependency 'bar' is deprecated but has un-deprecated dependents. Either
        un-deprecate 'bar' or deprecate it and all of its dependents.
      EOS
    end
  end

  describe "#audit_deps" do
    test_each([
      ["homebrew/core", ["Dependency 'pkg-config' is an alias; use the canonical name 'pkgconf'."]],
      ["thirdparty/tap", []],
    ]) do |tap, messages|
      it "checks the pkg-config dependency in #{tap}" do
        f = formula("foo", tap: Tap.fetch(tap), url: "foo-1.0") do
          T.bind(self, T.class_of(Formula))
          depends_on "pkg-config" => :build
        end
        allow(described_class).to receive(:aliases).and_return(["pkg-config"])
        allow(f.deps.first).to receive(:to_formula).and_return(formula("pkgconf", url: "pkgconf-1.0"))
        auditor = described_class.new(f)

        auditor.audit_deps
        expect(auditor.problems.map { |problem| problem[:message] }).to eq(messages)
      end
    end

    context "with a homebrew/core staging branch" do
      let(:auditor) { formula_auditor("foo", test_formula_source(name: "foo"), core_tap: true, tap_audit: true) }

      before do
        event = mktmpdir/"event.json"
        event.write JSON.generate(pull_request: { base: {
          ref:  "python@3.14-staging",
          repo: { name: "homebrew-core", owner: { login: "Homebrew" } },
        } })
        ENV["GITHUB_EVENT_PATH"] = event.to_s
        auditor
        deps = %w[python@3.13 python@3.14 openssl@1 openssl@3].map { |name| instance_double(Formula, name:) }
        allow(auditor.formula).to receive(:runtime_formula_dependencies).with(undeclared: false).and_return(deps)

        Homebrew::SimulateSystem.with(os: :macos) { auditor.audit_deps }
      end

      it "ignores only the formula being migrated" do
        expect(auditor.problems)
          .to contain_exactly(a_hash_including(message: /dependencies:\n  openssl@1, openssl@3\n/))
      end
    end

    context "with a deprecated dependency" do
      let!(:fa) do
        formula_auditor "foo", <<~RUBY, core_tap: true
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tgz"
            homepage "https://brew.sh"

            depends_on "bar"
          end
        RUBY
      end

      before do
        f_bar = formula("bar") do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/bar-1.0.tgz"
          deprecate! date: "2020-01-01", because: :unmaintained
          disable! date: "2021-01-01", because: :unmaintained
        end
        allow(fa.formula.deps.first).to receive(:to_formula).and_return(f_bar)
        fa.audit_deps
      end

      it "only asks dependents to be disabled" do
        expect(fa.problems.map { |problem| problem[:message] }.grep(/but has un-/))
          .to contain_exactly(a_string_starting_with("Dependency 'bar' is disabled"))
      end
    end
  end

  describe "#audit_deps a dependency on a macOS-provided keg-only formula" do
    describe "which is allowlisted" do
      subject(:f_a) { fa }

      let(:fa) do
        formula_auditor "foo", <<~RUBY, new_formula: true
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tgz"
            homepage "https://brew.sh"

            depends_on "openssl"
          end
        RUBY
      end

      let(:f_openssl) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/openssl-1.0.tgz"
          homepage "https://brew.sh"

          keg_only :provided_by_macos
        end
      end

      before do
        allow(fa.formula.deps.first)
          .to receive(:to_formula).and_return(f_openssl)
        fa.audit_deps
      end

      it(:problems) { expect(f_a.problems).to be_empty }
    end

    describe "which is not allowlisted", :needs_macos do
      subject(:f_a) { fa }

      let(:fa) do
        formula_auditor "foo", <<~RUBY, new_formula: true, core_tap: true
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tgz"
            homepage "https://brew.sh"

            depends_on "bc"
          end
        RUBY
      end

      let(:f_bc) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/bc-1.0.tgz"
          homepage "https://brew.sh"

          keg_only :provided_by_macos
        end
      end

      before do
        allow(fa.formula.deps.first)
          .to receive(:to_formula).and_return(f_bc)
        fa.audit_deps
      end

      it(:new_formula_problems) do
        expect(f_a.new_formula_problems)
          .to include(a_hash_including(message: a_string_matching(/is provided by macOS/)))
      end
    end
  end

  describe "#audit_deps dependency tag" do
    subject(:f_a) { fa }

    let(:core_tap) { false }
    let(:tag) { :build }
    let(:fa) do
      formula_auditor "foo", <<~RUBY, core_tap:
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          homepage "https://brew.sh"

          depends_on "bar" => #{tag.inspect}
        end
      RUBY
    end
    let(:f_bar) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/bar-1.0.tgz"
        homepage "https://brew.sh"
      end
    end

    before do
      allow(fa.formula.deps.first).to receive(:to_formula).and_return(f_bar)
      fa.audit_deps
    end

    describe ":build" do
      it(:problems) { expect(f_a.problems).to be_empty }
    end

    describe ":run" do
      let(:tag) { :run }

      it(:problems) do
        expect(f_a.problems).to include(a_hash_including(message: a_string_matching(/is a no-op/)))
      end
    end

    describe ":linked" do
      let(:tag) { :linked }

      it(:problems) do
        expect(f_a.problems).to include(a_hash_including(message: a_string_matching(/is a no-op/)))
      end
    end

    describe ":optional" do
      let(:tag) { :optional }

      it(:problems) { expect(f_a.problems).to be_empty }
    end

    describe ":optional in core tap" do
      let(:tag) { :optional }

      let(:core_tap) { true }

      it(:problems) do
        expect(f_a.problems).to include(a_hash_including(message: a_string_matching(/should not have optional/)))
      end
    end

    describe "when invalid" do
      let(:tag) { :foo }

      it(:problems) do
        expect(f_a.problems).to include(a_hash_including(message: a_string_matching(/is not a valid tag/)))
      end
    end

    describe "when undefined option" do
      let(:tag) { "with-debug" }

      it(:problems) do
        expect(f_a.problems).to include(a_hash_including(message: a_string_matching(/does not define option/)))
      end
    end

    describe "when defined option" do
      let(:tag) { "with-debug" }
      let(:f_bar) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/bar-1.0.tgz"
          homepage "https://brew.sh"
          option "with-debug"
        end
      end

      it(:problems) { expect(f_a.problems).to be_empty }
    end

    test_each([
      ["with-xcode", :recommended, []],
      ["without-xcode", :optional, []],
      ["with-xcode", :build, [/does not define option: "with-xcode"/]],
    ]) do |option, requirement_tag, messages|
      describe "when the option is #{option} and the dependency's Xcode requirement is #{requirement_tag}" do
        let(:tag) { option }
        let(:f_bar) do
          formula do
            T.bind(self, T.class_of(Formula))
            url "https://brew.sh/bar-1.0.tgz"
            depends_on xcode: requirement_tag
          end
        end

        it(:problems) { expect(f_a.problems.map { |problem| problem[:message] }).to match(messages) }
      end
    end
  end

  describe "#audit_deps requirements" do
    test_each([
      [:optional, true, ["Formulae in homebrew/core should not have optional or recommended requirements"]],
      [:recommended, true, ["Formulae in homebrew/core should not have optional or recommended requirements"]],
      [:build, true, []],
      [:optional, false, []],
    ]) do |requirement_tag, core_tap, messages|
      it "audits an Xcode requirement tagged #{requirement_tag} when core_tap is #{core_tap}" do
        fa = formula_auditor("foo", <<~RUBY, core_tap:)
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tgz"
            depends_on xcode: #{requirement_tag.inspect}
          end
        RUBY

        fa.audit_deps
        expect(fa.problems.map { |problem| problem[:message] }).to eq(messages)
      end
    end
  end

  describe "#audit_glibc" do
    test_each([
      ["glibc", "1.0", ["The glibc version must match the system glibc used to build Linux bottles in CI " \
                        "(#{OS::LINUX_GLIBC_CI_VERSION}). " \
                        "The glibc formula lets users with older versions use these bottles."]],
      ["glibc", OS::LINUX_GLIBC_CI_VERSION, []],
      ["foo", "1.0", []],
    ]) do |name, version, messages|
      it "audits #{name} #{version} in homebrew/core" do
        fa = formula_auditor name, <<~RUBY, core_tap: true
          class #{name.capitalize} < Formula
            url "https://brew.sh/#{name}-#{version}.tgz"
          end
        RUBY

        fa.audit_glibc
        expect(fa.problems.map { |problem| problem[:message] }).to eq(messages)
      end
    end
  end

  describe "#audit_deps when formula lacks OS requirement but has OS-specific dependency" do
    subject(:f_a) { fa }

    let(:fa) do
      formula_auditor "foo", <<~RUBY, core_tap: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          homepage "https://brew.sh"

          depends_on "os-only"
        end
      RUBY
    end
    let(:f_os_only) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/os-only-1.0.tgz"
        homepage "https://brew.sh"

        depends_on :macos
      end
    end

    before do
      allow(fa.formula.deps.first).to receive(:to_formula).and_return(f_os_only)
    end

    describe "for macOS when running on Linux" do
      around do |example|
        Homebrew::SimulateSystem.with(os: :linux) do
          example.run
        end
      end

      it "reports missing requirement" do
        fa.audit_deps
        expect(f_a.problems).to include(a_hash_including(message: a_string_matching(/has a macOS requirement/)))
      end
    end

    describe "for Linux when running on macOS" do
      let(:f_os_only) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/os-only-1.0.tgz"
          homepage "https://brew.sh"

          depends_on :linux
        end
      end

      around do |example|
        Homebrew::SimulateSystem.with(os: :macos) do
          example.run
        end
      end

      it "reports missing requirement" do
        fa.audit_deps
        expect(f_a.problems).to include(a_hash_including(message: a_string_matching(/has a Linux requirement/)))
      end
    end
  end

  describe "#audit_deps when a core formula has a libomp dependency" do
    subject do
      fa = formula_auditor "foo", <<~RUBY, core_tap: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          homepage "https://brew.sh"

          depends_on "libomp"
        end
      RUBY
      fa.audit_deps
      fa.problems.first&.fetch(:message)
    end

    describe "on Linux" do
      around do |example|
        Homebrew::SimulateSystem.with(os: :linux) do
          example.run
        end
      end

      it { is_expected.to include("should not use 'libomp' on Linux") }
    end

    describe "on macOS" do
      around do |example|
        Homebrew::SimulateSystem.with(os: :macos) do
          example.run
        end
      end

      it { is_expected.to be_nil }
    end
  end

  describe "#audit_stable_version" do
    subject do
      fa = described_class.new(Formulary.from_path(formula_path), git: true)
      fa.audit_stable_version
      fa.problems.first&.fetch(:message)
    end

    # Mock tap behaviour the Formula helper expects (e.g. PyPI lookups, audit exceptions).
    before do
      origin_formula_path.dirname.mkpath
      origin_formula_path.write <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tar.gz"
          sha256 "31cccfc6630528db1c8e3a06f6decf2a370060b982841cfab2b8677400a5092e"
          revision 2
          version_scheme 1
        end
      RUBY

      origin_tap_path.mkpath
      origin_tap_path.cd do
        system "git", "init"
        system "git", "add", "--all"
        system "git", "commit", "-m", "init"
      end

      tap_path.mkpath
      tap_path.cd do
        system "git", "clone", origin_tap_path, "."
      end
    end

    describe "versions when uncommitted should not change formatting" do
      before { formula_gsub "foo-1.0.tar.gz", "foo-1.0.0.tar.gz" }

      it { is_expected.to match("Stable: version should not change from 1.0 to 1.0.0") }
    end

    describe "versions when uncommitted should not decrease" do
      before { formula_gsub "foo-1.0.tar.gz", "foo-0.9.tar.gz" }

      it { is_expected.to match("Stable: version should not decrease (from 1.0 to 0.9)") }
    end

    describe "versions when committed can decrease" do
      before do
        formula_gsub_origin_commit "revision 2"
        formula_gsub_origin_commit "foo-1.0.tar.gz", "foo-0.9.tar.gz"
      end

      it { is_expected.to be_nil }
    end

    describe "versions can decrease with version_scheme increased" do
      before do
        formula_gsub "revision 2"
        formula_gsub "foo-1.0.tar.gz", "foo-0.9.tar.gz"
        formula_gsub "version_scheme 1", "version_scheme 2"
      end

      it { is_expected.to be_nil }
    end
  end

  describe "#audit_revision dependency relationships" do
    subject do
      fa = described_class.new(Formulary.from_path(formula_path), git: true)
      fa.audit_revision
      fa.problems.first&.fetch(:message)
    end

    before do
      origin_formula_path.dirname.mkpath
      origin_formula_path.write <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tar.gz"
          sha256 "31cccfc6630528db1c8e3a06f6decf2a370060b982841cfab2b8677400a5092e"
          revision 2
          version_scheme 1
        end
      RUBY

      origin_tap_path.mkpath
      origin_tap_path.cd do
        system "git", "init"
        system "git", "add", "--all"
        system "git", "commit", "-m", "init"
      end

      tap_path.mkpath
      tap_path.cd do
        system "git", "clone", origin_tap_path, "."
      end
    end

    describe "new formulae should not have a revision" do
      it "doesn't allow new formulae to have a revision" do
        fa = formula_auditor "foo", <<~RUBY, new_formula: true
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tgz"
            revision 1
          end
        RUBY

        fa.audit_revision

        expect(fa.new_formula_problems).to include(
          a_hash_including(message: a_string_matching(/should not define a revision/)),
        )
      end
    end

    describe "revisions should not be removed when first committed above 0" do
      it { is_expected.to be_nil }
    end

    describe "revisions with the same version, should not decrease" do
      before { formula_gsub_origin_commit "revision 2", "revision 1" }

      it { is_expected.to match("`revision` should not decrease (from 2 to 1)") }
    end

    describe "revisions should not be removed with the same version" do
      before { formula_gsub_origin_commit "revision 2" }

      it { is_expected.to match("`revision` should not decrease (from 2 to 0)") }
    end

    describe "revisions should not decrease with the same, uncommitted version" do
      before { formula_gsub "revision 2", "revision 1" }

      it { is_expected.to match("`revision` should not decrease (from 2 to 1)") }
    end

    describe "revisions should be removed with a newer version" do
      before { formula_gsub_origin_commit "foo-1.0.tar.gz", "foo-1.1.tar.gz" }

      it { is_expected.to match("`revision 2` should be removed") }
    end

    describe "revisions should be removed with a newer local version" do
      before { formula_gsub "foo-1.0.tar.gz", "foo-1.1.tar.gz" }

      it { is_expected.to match("`revision 2` should be removed") }
    end

    describe "revisions should not warn on a newer version revision removal" do
      before do
        formula_gsub_origin_commit "revision 2", ""
        formula_gsub_origin_commit "foo-1.0.tar.gz", "foo-1.1.tar.gz"
      end

      it { is_expected.to be_nil }
    end

    describe "revisions should not warn when revision from previous version matches current revision" do
      before do
        formula_gsub_origin_commit "foo-1.0.tar.gz", "foo-1.1.tar.gz"
        formula_gsub_origin_commit "revision 2", "# no revision"
        formula_gsub_origin_commit "# no revision", "revision 1"
        formula_gsub_origin_commit "revision 1", "revision 2"
      end

      it { is_expected.to be_nil }
    end

    describe "revisions should only increment by 1 with an uncommitted version" do
      before do
        formula_gsub "foo-1.0.tar.gz", "foo-1.1.tar.gz"
        formula_gsub "revision 2", "revision 4"
      end

      it { is_expected.to match("`revision` should only increment by 1") }
    end

    describe "revisions should not warn on past increment by more than 1" do
      before do
        formula_gsub_origin_commit "revision 2", "# no revision"
        formula_gsub_origin_commit "foo-1.0.tar.gz", "foo-1.1.tar.gz"
        formula_gsub_origin_commit "# no revision", "revision 3"
      end

      it { is_expected.to be_nil }
    end
  end

  def build_formula_for_audit(tap:, tap_path:, name:, compatibility_version: nil, revision: 0, depends_on: [])
    path = tap_path/"Formula/#{name}.rb"
    path.dirname.mkpath
    path.write(test_formula_source(name:, compatibility_version:, revision:, depends_on:))

    Formulary.clear_cache
    formula = Formulary.from_path(path)
    allow(formula).to receive_messages(tap:, full_name: "#{tap.name}/#{name}")

    formula
  end

  def dependency_stub(name)
    instance_double(Dependency, name:)
  end

  def stub_committed_info(auditor, default:, overrides: {})
    allow(auditor).to receive(:committed_version_info) do |*_args, **kwargs|
      formula = kwargs.fetch(:formula, auditor.formula)
      raw = overrides.fetch(formula, default)
      committed = raw.map { |info| info ? info.dup : {} }
      committed.each do |info|
        info[:version] ||= formula.stable&.version
        info[:revision] = info.fetch(:revision, formula.revision)
        info[:compatibility_version] = info.fetch(:compatibility_version, formula.compatibility_version)
        info[:version_scheme] = info.fetch(:version_scheme, formula.version_scheme)
      end
      committed.each(&:compact!)
      committed
    end
  end

  def stub_changed_paths(auditor, all_paths:, filtered_paths: all_paths)
    allow(auditor).to receive(:changed_formulae_paths) do |_tap_arg, only_names: nil|
      only_names ? filtered_paths : all_paths
    end
  end

  describe "#changed_formulae_paths" do
    let(:tap) { Tap.fetch("homebrew/changed-paths") }
    let(:tap_path) { mktmpdir }
    let(:target_formula) do
      build_formula_for_audit(
        tap:,
        tap_path:,
        name:     "bar",
      )
    end
    let(:auditor) { described_class.new(target_formula, git: true) }

    before { allow(tap).to receive_messages(git?: true, path: tap_path) }

    it "excludes tap metadata when formulae live at the root" do
      root = Tap.fetch("user/root-formulae")
      allow(root).to receive_messages(git?: true, path: mktmpdir)
      write_test_file(root.path/"foo.rb", test_formula_source(name: "foo"))
      write_test_file(root.path/"formula_renames.json", "{}")
      allow(Utils).to receive_messages(popen_read: "base", safe_popen_read: "foo.rb\nformula_renames.json\n")

      expect(auditor.changed_formulae_paths(root)).to eq([root.path/"foo.rb"])
    end

    it "resolves sharded formula paths when filtering by names" do
      (tap_path/"Formula/f/foo.rb").dirname.mkpath
      (tap_path/"Formula/f/foo.rb").write(test_formula_source(name: "foo"))
      allow(tap).to receive(:formula_files_by_name)
        .and_return({ "foo" => tap_path/"Formula/f/foo.rb", "bar" => tap_path/"Formula/bar.rb" })
      allow(Utils).to receive(:popen_read).and_call_original
      allow(Utils).to receive(:popen_read).with(Utils::Git.git, "-C", tap.path, "merge-base", "origin/HEAD", "HEAD")
                                          .and_return("merge-base-sha\n")
      allow(Utils).to receive(:safe_popen_read).and_return("Formula/f/foo.rb\n")

      paths = auditor.changed_formulae_paths(tap, only_names: ["foo"])

      expect(paths).to eq([tap_path/"Formula/f/foo.rb"])
    end

    it "diffs against the merge-base with origin/HEAD", :aggregate_failures do
      (tap_path/"Formula/f/foo.rb").dirname.mkpath
      (tap_path/"Formula/f/foo.rb").write(test_formula_source(name: "foo"))
      allow(tap).to receive(:formula_files_by_name).and_return({ "foo" => tap_path/"Formula/f/foo.rb" })
      allow(Utils).to receive(:popen_read).and_call_original
      allow(Utils).to receive(:popen_read).with(Utils::Git.git, "-C", tap.path, "merge-base", "origin/HEAD", "HEAD")
                                          .and_return("merge-base-sha\n")
      expect(Utils).to receive(:safe_popen_read).with(Utils::Git.git, "-C", tap.path, "diff", "--name-only",
                                                      "merge-base-sha")
                                                .and_return("Formula/f/foo.rb\n")

      expect(auditor.changed_formulae_paths(tap, only_names: ["foo"])).to eq([tap_path/"Formula/f/foo.rb"])
    end
  end

  describe "#committed_version_info" do
    let(:tap_path) { Pathname("#{mktmpdir}/committed-version-info-tap") }
    let(:tap) do
      instance_double(
        Tap,
        git?:        true,
        core_tap?:   false,
        path:        tap_path,
        formula_dir: tap_path/"Formula",
        name:        "homebrew/core",
      )
    end
    let(:target_formula) do
      build_formula_for_audit(
        tap:,
        tap_path:,
        name:     "foo",
      )
    end
    let(:formula_versions) { instance_double(FormulaVersions) }

    it "walks history from the merge-base with origin/HEAD" do
      allow(Utils).to receive(:popen_read).and_call_original
      allow(Utils).to receive(:popen_read).with(Utils::Git.git, "-C", tap.path, "merge-base", "origin/HEAD", "HEAD")
                                          .and_return("merge-base-sha\n")
      allow(FormulaVersions).to receive(:new).with(target_formula).and_return(formula_versions)
      expect(formula_versions).to receive(:rev_list).with("merge-base-sha")

      described_class.new(target_formula, git: true).committed_version_info
    end

    context "with two revisions in the formula's history" do
      let(:auditor) { described_class.new(target_formula, git: true) }

      def history_path = Pathname("Formula/foo.rb")

      before { allow(FormulaVersions).to receive(:new).with(target_formula).and_return(formula_versions) }

      it "walks the history of a formula only once" do
        allow(formula_versions).to receive(:formula_at_revision).and_yield(target_formula)
        expect(formula_versions).to receive(:rev_list).once
                                                      .and_yield("newer-sha", history_path)
                                                      .and_yield("older-sha", history_path)

        2.times { auditor.committed_version_info }
      end

      it "stops at a revision that needs an unsupported macOS version", :aggregate_failures do
        allow(formula_versions).to receive(:rev_list).and_yield("newer-sha", history_path)
                                                     .and_yield("older-sha", history_path)
        expect(formula_versions).to receive(:formula_at_revision).once.and_raise(MacOSVersion::Error.new(:tiger))

        expect(auditor.committed_version_info).to eq([{}, {}])
      end
    end
  end

  # Makes `committed` the only revision of the audited formula in the Git history of its tap.
  def stub_committed_formula(auditor, committed)
    formula_versions = instance_double(FormulaVersions)
    allow(auditor.formula).to receive(:tap).and_return(instance_double(Tap, git?: true, path: mktmpdir))
    allow(FormulaVersions).to receive(:new).with(auditor.formula).and_return(formula_versions)
    allow(formula_versions).to receive(:rev_list).and_yield("committed-sha", Pathname("Formula/foo.rb"))
    allow(formula_versions).to receive(:formula_at_revision).and_yield(committed)
  end

  describe "#audit_version_scheme" do
    def version_scheme_auditor(version_scheme)
      formula_auditor "foo", <<~RUBY, git: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          version_scheme #{version_scheme}
        end
      RUBY
    end

    test_each([
      [0, 1, ["`version_scheme` should not decrease (from 1 to 0)"]],
      [3, 1, ["`version_scheme` should only increment by 1"]],
      [2, 1, []],
      [1, 1, []],
    ]) do |version_scheme, committed_version_scheme, messages|
      it "audits version_scheme #{version_scheme} when version_scheme #{committed_version_scheme} is committed" do
        fa = version_scheme_auditor(version_scheme)
        stub_committed_formula(fa, version_scheme_auditor(committed_version_scheme).formula)

        fa.audit_version_scheme
        expect(fa.problems.map { |problem| problem[:message] }).to eq(messages)
      end
    end

    it "accepts any version_scheme when the formula has no Git history" do
      fa = version_scheme_auditor(3)

      fa.audit_version_scheme
      expect(fa.problems).to be_empty
    end
  end

  describe "#audit_unconfirmed_checksum_change" do
    def checksum_auditor(url, sha256)
      formula_auditor "foo", <<~RUBY, git: true
        class Foo < Formula
          url "#{url}"
          sha256 "#{sha256}"
        end
      RUBY
    end

    test_each([
      ["https://brew.sh/foo-1.0.tgz", "a" * 64, ["stable sha256 changed without the url/version also changing; " \
                                                 "please create an issue upstream to rule out malicious " \
                                                 "circumstances and to find out why the file changed."]],
      ["https://brew.sh/foo-1.0.tgz", TEST_SHA256, []],
      ["https://brew.sh/foo-0.9.tgz", "a" * 64, []],
      ["https://example.com/foo-1.0.tgz", "a" * 64, []],
    ]) do |committed_url, committed_sha256, messages|
      it "audits a stable checksum when #{committed_url} with sha256 #{committed_sha256[0, 7]} is committed" do
        fa = checksum_auditor("https://brew.sh/foo-1.0.tgz", TEST_SHA256)
        stub_committed_formula(fa, checksum_auditor(committed_url, committed_sha256).formula)

        fa.audit_unconfirmed_checksum_change
        expect(fa.problems.map { |problem| problem[:message] }).to eq(messages)
      end
    end
  end

  describe "#audit_compatibility_version" do
    let(:tap_path) { Pathname("#{mktmpdir}/compat-tap") }
    let(:tap) do
      instance_double(
        Tap,
        git?:             true,
        core_tap?:        false,
        git_repository:   instance_double(GitRepository, origin_branch_name: "main"),
        audit_exceptions: {},
        formula_renames:  {},
        path:             tap_path,
        name:             "test/tap",
      )
    end
    let(:target_formula) do
      build_formula_for_audit(
        tap:,
        tap_path:,
        name:                  "foo",
        compatibility_version: 2,
      )
    end
    sig { returns(Homebrew::FormulaAuditor) }
    let(:auditor) { described_class.new(target_formula, git: true) }

    before do
      allow(tap).to receive_messages(formula_dir: tap_path/"Formula")
      allow(target_formula).to receive_messages(full_name: "test/tap/foo", recursive_dependencies: [])
      allow(Formulary).to receive(:factory).and_call_original
      allow(Formulary).to receive(:from_tap_path).with(tap_path/"Formula/foo.rb").and_return(target_formula)
    end

    it "ignores formulae without a previous commit" do
      stub_committed_info(auditor, default: [{}, {}])
      stub_changed_paths(auditor, all_paths: [])

      auditor.audit_compatibility_version

      expect(auditor.problems).to be_empty
    end

    it "allows a first compatibility_version 1 without dependent revision bumps" do
      stub_committed_info(auditor, default: [{ compatibility_version: nil }, { compatibility_version: nil }])
      stub_changed_paths(auditor, all_paths: [])
      allow(target_formula).to receive(:compatibility_version).and_return(1)

      auditor.audit_compatibility_version

      expect(auditor.problems).to be_empty
    end

    it "requires dependent revision bumps for a first compatibility_version 1 with a version change" do
      stub_committed_info(
        auditor,
        default: [{ version: Version.new("0.9"), compatibility_version: nil }] * 2,
      )
      stub_changed_paths(auditor, all_paths: [])
      allow(target_formula).to receive(:compatibility_version).and_return(1)

      auditor.audit_compatibility_version

      expect(auditor.problems).to include(
        a_hash_including(message: a_string_matching(/no recursive runtime dependent formulae increased/)),
      )
    end

    context "with existing committed compatibility_version" do
      before do
        stub_changed_paths(auditor, all_paths: [])
      end

      it "flags decreases" do
        stub_committed_info(
          auditor,
          default: [{ compatibility_version: 2 }, { compatibility_version: 2 }],
        )
        allow(target_formula).to receive(:compatibility_version).and_return(1)

        auditor.audit_compatibility_version

        expect(auditor.problems).to include(
          a_hash_including(message: a_string_matching(/should not decrease/)),
        )
      end

      it "flags increments larger than one" do
        allow(target_formula).to receive(:compatibility_version).and_return(3)
        stub_committed_info(
          auditor,
          default: [{ compatibility_version: 1 }, { compatibility_version: 1 }],
        )

        auditor.audit_compatibility_version

        expect(auditor.problems).to include(
          a_hash_including(message: a_string_matching(/should only increment by 1/)),
        )
      end

      it "allows unchanged compatibility_version" do
        allow(target_formula).to receive(:compatibility_version).and_return(1)
        stub_committed_info(
          auditor,
          default: [{ compatibility_version: 1 }, { compatibility_version: 1 }],
        )

        auditor.audit_compatibility_version

        expect(auditor.problems).to be_empty
      end
    end

    context "when compatibility_version increments by one" do
      let(:dependent_formula) do
        build_formula_for_audit(
          tap:,
          tap_path:,
          name:       "bar",
          revision:   2,
          depends_on: ["foo"],
        )
      end

      before do
        allow(dependent_formula).to receive_messages(full_name:            "test/tap/bar",
                                                     runtime_dependencies: [dependency_stub("foo")])
        allow(Formulary).to receive(:from_tap_path).with(tap_path/"Formula/bar.rb").and_return(dependent_formula)
        stub_changed_paths(auditor, all_paths: [tap_path/"Formula/foo.rb", tap_path/"Formula/bar.rb"])
      end

      it "flags missing dependent revision bumps" do
        stub_committed_info(
          auditor,
          default:   [{ compatibility_version: 1 }, { compatibility_version: 1 }],
          overrides: { dependent_formula => [{ revision: 2 }, { revision: 2 }] },
        )

        auditor.audit_compatibility_version

        expect(auditor.problems).to include(
          a_hash_including(
            message: a_string_matching(
              %r{no recursive runtime dependent formulae increased `revision` by 1.*https://docs\.brew\.sh/Formula-Cookbook#compatibility_version},
            ),
          ),
        )
      end

      it "flags a revision bump of a dependent that only needs it for building and testing" do
        allow(dependent_formula).to receive(:runtime_dependencies).and_call_original
        allow(dependent_formula).to receive(:deps).and_return([Dependency.new("foo", [:build, :test])])
        stub_committed_info(
          auditor,
          default:   [{ compatibility_version: 1 }, { compatibility_version: 1 }],
          overrides: { dependent_formula => [{ revision: 1 }, { revision: 1 }] },
        )

        auditor.audit_compatibility_version

        expect(auditor.problems).to include(
          a_hash_including(message: a_string_matching(/no recursive runtime dependent formulae increased/)),
        )
      end

      it "accepts a dependent revision bump" do
        stub_committed_info(
          auditor,
          default:   [{ compatibility_version: 1 }, { compatibility_version: 1 }],
          overrides: { dependent_formula => [{ revision: 1 }, { revision: 1 }] },
        )

        auditor.audit_compatibility_version

        expect(auditor.problems).to be_empty
      end

      it "ignores missing dependent revision bumps for unsupported platform" do
        allow(target_formula).to receive(:valid_platform?).and_return(false)
        stub_committed_info(
          auditor,
          default:   [{ compatibility_version: 1 }, { compatibility_version: 1 }],
          overrides: { dependent_formula => [{ revision: 2 }, { revision: 2 }] },
        )

        auditor.audit_compatibility_version

        expect(auditor.problems).to be_empty
      end
    end
  end

  describe "#audit_dependencies_compatibility_version" do
    let(:dependency) do
      formula "bar" do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/bar-1.0.tgz"
      end
    end
    let(:fa) do
      formula_auditor "foo", <<~RUBY, git: true
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          depends_on "bar"
        end
      RUBY
    end

    before do
      stub_formula_loader(dependency, dependency.name, call_original: true)
      allow(fa.formula).to receive(:core_formula?).and_return(true)
      allow(dependency).to receive(:core_formula?).and_return(true)
    end

    it "asks a newly added dependency without one to define compatibility_version 1" do
      stub_committed_info(fa, default: [{}, {}])

      fa.audit_dependencies_compatibility_version

      expect(fa.problems).to include(
        a_hash_including(message: a_string_matching(/`bar` should define `compatibility_version 1`/)),
      )
    end

    it "ignores an implicit dependency" do
      stub_committed_info(fa, default: [{}, {}])
      allow(fa.formula).to receive(:deps).and_return([Dependency.new(dependency.name, [:build, :implicit])])

      fa.audit_dependencies_compatibility_version

      expect(fa.problems).to be_empty
    end

    it "ignores a dependency that was already there" do
      stub_committed_info(fa, default: [{}, { dependency_names: ["bar"] }])

      fa.audit_dependencies_compatibility_version

      expect(fa.problems).to be_empty
    end

    it "ignores a newly added dependency that defines compatibility_version" do
      stub_committed_info(fa, default: [{}, {}])
      allow(dependency).to receive(:compatibility_version).and_return(1)

      fa.audit_dependencies_compatibility_version

      expect(fa.problems).to be_empty
    end

    it "ignores a newly added dependency whose formula is unavailable", :no_api do
      allow(fa.formula).to receive(:deps).and_return([Dependency.new("missing"), *fa.formula.deps])

      fa.audit_dependencies_compatibility_version

      expect(fa.problems.map { |problem| problem[:message] })
        .to contain_exactly(a_string_matching(/`bar` should define `compatibility_version 1`/))
    end
  end

  describe "#audit_revision" do
    subject(:auditor) { described_class.new(target_formula, git: true) }

    let(:tap_path) { mktmpdir/"revision-tap" }
    let(:tap) do
      instance_double(
        Tap,
        git?:             true,
        core_tap?:        true,
        git_repository:   instance_double(GitRepository, origin_branch_name: "main"),
        audit_exceptions: {},
        formula_renames:  {},
        path:             tap_path,
        name:             "test/tap",
      )
    end
    let(:dependency_names) { ["foo"] }
    let(:target_formula) do
      build_formula_for_audit(
        tap:,
        tap_path:,
        name:       "bar",
        revision:   current_revision,
        depends_on: dependency_names,
      )
    end
    let(:dependency_formula) do
      build_formula_for_audit(
        tap:,
        tap_path:,
        name:                  "foo",
        compatibility_version: 1,
        revision:              0,
      )
    end

    def current_revision = 2

    before do
      allow(tap).to receive_messages(formula_dir: tap_path/"Formula")
      dependencies = dependency_names.map { |name| dependency_stub(name) }
      allow(target_formula).to receive_messages(full_name: "test/tap/bar", runtime_dependencies: dependencies)
      allow(Formulary).to receive(:factory).and_call_original
      allow(Formulary).to receive(:from_tap_path).with(tap_path/"Formula/bar.rb").and_return(target_formula)
      allow(Formulary).to receive(:from_tap_path).with(tap_path/"Formula/foo.rb").and_return(dependency_formula)
    end

    it "ignores revision changes when not incremented by one" do
      stub_committed_info(
        auditor,
        default: [{ revision: current_revision }, { revision: current_revision }],
      )
      stub_changed_paths(auditor, all_paths: [], filtered_paths: [])

      auditor.audit_revision

      expect(auditor.problems).to be_empty
    end

    def stub_revision_increment
      stub_committed_info(
        auditor,
        default: [{ revision: current_revision - 1 }, { revision: current_revision - 1 }],
      )
    end

    context "with a revision increment" do
      before { stub_revision_increment }

      it "allows revision increases when there are no runtime dependencies" do
        allow(target_formula).to receive(:runtime_dependencies).and_return([])
        stub_changed_paths(auditor, all_paths: [], filtered_paths: [])

        auditor.audit_revision

        expect(auditor.problems).to be_empty
      end

      it "allows revision increases when dependencies are unchanged" do
        stub_changed_paths(auditor, all_paths: [], filtered_paths: [])

        auditor.audit_revision

        expect(auditor.problems).to be_empty
      end
    end

    context "with a revision increment when dependencies change" do
      before do
        stub_revision_increment
        stub_changed_paths(auditor, all_paths:      [tap_path/"Formula/foo.rb"],
                                    filtered_paths: [tap_path/"Formula/foo.rb"])
      end

      it "ignores dependency changes without a version bump" do
        stub_committed_info(
          auditor,
          default:   [{ revision: current_revision - 1 }, { revision: current_revision - 1 }],
          overrides: { dependency_formula => [{ version: "1.0" }, { version: "1.0" }] },
        )
        allow(dependency_formula).to receive(:compatibility_version).and_return(0)

        auditor.audit_revision

        expect(auditor.problems).to be_empty
      end

      it "flags missing compatibility_version bumps" do
        stub_committed_info(
          auditor,
          default:   [{ revision: current_revision - 1 }, { revision: current_revision - 1 }],
          overrides: { dependency_formula => [{ version: "0.9", compatibility_version: 1 },
                                              { version: "0.9", compatibility_version: 1 }] },
        )
        allow(dependency_formula).to receive(:compatibility_version).and_return(1)

        auditor.audit_revision

        expect(auditor.problems).to include(
          a_hash_including(
            message: a_string_matching(
              %r{must increase `compatibility_version` by 1 in the same PR: foo \(1 to 2\).*https://docs\.brew\.sh/Formula-Cookbook#compatibility_version},
            ),
          ),
        )
      end

      it "ignores a changed dependency only needed for building and testing" do
        allow(target_formula).to receive(:runtime_dependencies).and_call_original
        allow(target_formula).to receive(:deps).and_return([Dependency.new("foo", [:build, :test])])
        stub_committed_info(
          auditor,
          default:   [{ revision: current_revision - 1 }, { revision: current_revision - 1 }],
          overrides: { dependency_formula => [{ version: "0.9", compatibility_version: 1 },
                                              { version: "0.9", compatibility_version: 1 }] },
        )
        allow(dependency_formula).to receive(:compatibility_version).and_return(1)

        auditor.audit_revision

        expect(auditor.problems).to be_empty
      end

      it "accepts compatibility_version bumps of one" do
        stub_committed_info(
          auditor,
          default:   [{ revision: current_revision - 1 }, { revision: current_revision - 1 }],
          overrides: { dependency_formula => [{ compatibility_version: 1 }, { compatibility_version: 1 }] },
        )
        allow(dependency_formula).to receive(:compatibility_version).and_return(2)

        auditor.audit_revision

        expect(auditor.problems).to be_empty
      end
    end
  end

  describe "#audit_versioned_keg_only" do
    specify "it warns when a versioned formula is not `keg_only`" do
      fa = formula_auditor "foo@1.1", <<~RUBY, core_tap: true
        class FooAT11 < Formula
          url "https://brew.sh/foo-1.1.tgz"
        end
      RUBY

      fa.audit_versioned_keg_only

      expect(fa.problems.first[:message])
        .to match("Versioned formulae in homebrew/core should use `keg_only :versioned_formula`")
    end

    specify "it warns when a versioned formula has an incorrect `keg_only` reason", :every_os do
      fa = formula_auditor "foo@1.1", <<~RUBY, core_tap: true
        class FooAT11 < Formula
          url "https://brew.sh/foo-1.1.tgz"

          keg_only :provided_by_macos
        end
      RUBY

      fa.audit_versioned_keg_only

      expect(fa.problems.first[:message])
        .to match("Versioned formulae in homebrew/core should use `keg_only :versioned_formula`")
    end

    specify "it does not warn when a versioned formula has `keg_only :versioned_formula`" do
      fa = formula_auditor "foo@1.1", <<~RUBY, core_tap: true
        class FooAT11 < Formula
          url "https://brew.sh/foo-1.1.tgz"

          keg_only :versioned_formula
        end
      RUBY

      fa.audit_versioned_keg_only

      expect(fa.problems).to be_empty
    end
  end

  describe "#audit_duplicate_formula" do
    before do
      allow(Homebrew::API::Internal).to receive(:formula_hashes).and_return(
        { "foo" => { "stable_url_args" => ["https://brew.sh/foo-1.0.tgz"] },
          "bar" => { "stable_url_args" => ["https://foo.com/bar-1.0.tgz"] } },
      )
    end

    specify "it warns if new formula uses the same URL as already existing package" do
      fa = formula_auditor "duplicate-foo", <<~RUBY, new_formula: true, core_tap: true, online: true
        class DuplicateFoo < Formula
          url "https://brew.sh/foo-1.0.tgz"
        end
      RUBY

      fa.audit_duplicate_formula

      expect(fa.new_formula_problems.first[:message])
        .to match("Possible duplicate, this formula has the same stable URL as `foo`")
    end

    specify "it does not warn about duplicates if formula is not new" do
      fa = formula_auditor "duplicate-foo", <<~RUBY, new_formula: false, core_tap: true, online: true
        class DuplicateFoo < Formula
          url "https://brew.sh/foo-1.0.tgz"
        end
      RUBY

      fa.audit_duplicate_formula

      expect(fa.new_formula_problems).to be_empty
    end

    specify "it skips the duplicate check offline when no packages data is cached" do
      fa = formula_auditor "duplicate-foo", <<~RUBY, new_formula: true, core_tap: true, online: false
        class DuplicateFoo < Formula
          url "https://brew.sh/foo-1.0.tgz"
        end
      RUBY
      allow(Homebrew::API::Internal).to receive(:cached_packages_json_file_path)
        .and_return(Pathname("/nonexistent/packages.jws.json"))

      fa.audit_duplicate_formula

      expect(fa.new_formula_problems).to be_empty
    end
  end

  describe "#audit_conflicts" do
    before do
      # We don't really test the formula text retrieval here
      allow(Formulary).to receive(:formula_contents).and_return("")
    end

    context "when conflicting with non-existing formula" do
      let(:fa) do
        foo = formula("foo") do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/bar-1.0.tgz"

          conflicts_with "bar"
        end

        described_class.new foo
      end

      specify "it warns", :no_api do
        fa.audit_conflicts

        expect(fa.problems.fetch(0)[:message])
          .to match("Can't find conflicting formula \"bar\"")
      end
    end

    context "when conflicting with itself" do
      let(:foo) do
        formula("foo") do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/bar-1.0.tgz"

          conflicts_with "foo"
        end
      end

      specify "it warns", :no_api do
        stub_formula_loader foo

        fa = described_class.new foo
        fa.audit_conflicts

        expect(fa.problems.fetch(0)[:message]).to match("Formula should not conflict with itself")
      end
    end

    context "when another formula does not have a symmetric conflict" do
      let(:bar) do
        formula("bar") do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/bar-1.0.tgz"

          conflicts_with "foo"
        end
      end

      before do
        stub_formula_loader(formula("gcc", url: "gcc-1.0"))
        stub_formula_loader(formula("glibc", url: "glibc-1.0"))

        foo = formula("foo", url: "https://brew.sh/foo-1.0.tgz")
        stub_formula_loader foo
      end

      specify "it warns", :no_api do
        fa = described_class.new bar
        fa.audit_conflicts

        expect(fa.problems.fetch(0)[:message]).to match("Formula foo should also have a conflict declared with bar")
      end
    end

    def conflict_messages(formula)
      fa = described_class.new(formula)
      fa.audit_conflicts
      fa.problems.map { |problem| problem[:message] }
    end

    def conflicting_formula(name, conflict)
      formula(name) do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/#{name}-1.0.tgz"

        conflicts_with conflict
      end
    end

    context "when a conflict is declared with the old name of a renamed formula", :no_api do
      it "asks for the canonical name" do
        foo = conflicting_formula("foo", "oldbar")
        bar = conflicting_formula("bar", "foo")
        stub_formula_loader foo
        stub_formula_loader bar, "oldbar"
        allow(CoreTap.instance).to receive(:formula_renames).and_return({ "oldbar" => "bar" })

        expect(conflict_messages(foo))
          .to eq(["Formula conflict should be declared using canonical name (bar) instead of 'oldbar'"])
      end

      it "asks for the canonical name in the conflicting formula" do
        foo = conflicting_formula("foo", "bar")
        stub_formula_loader foo, "oldfoo"
        stub_formula_loader conflicting_formula("bar", "oldfoo")
        allow(CoreTap.instance).to receive(:formula_renames).and_return({ "oldfoo" => "foo" })

        expect(conflict_messages(foo))
          .to eq(["Formula bar conflict should be declared using canonical name (foo) instead of 'oldfoo'"])
      end
    end

    it "ignores a conflict with a formula in a tap that is not installed", :no_api do
      expect(conflict_messages(conflicting_formula("foo", "user/repo/bar"))).to be_empty
    end

    it "reports a conflict with a formula that several taps provide" do
      allow(Formulary).to receive(:factory).with("bar").and_raise(TapFormulaAmbiguityError.new("bar", []))

      expect(conflict_messages(conflicting_formula("foo", "bar"))).to eq(['Ambiguous conflicting formula "bar".'])
    end
  end

  describe "#audit_eol" do
    def eol_auditor(name = "foo", stanza: "", **options)
      formula_auditor name, <<~RUBY, { core_tap: true, online: true }.merge(options)
        class #{Formulary.class_s(name)} < Formula
          url "https://brew.sh/foo-1.2.3.tgz"
          #{stanza}
        end
      RUBY
    end

    it "reports an end-of-life product with the date its support ended" do
      eol_data = { "result" => { "isEol" => true, "eolFrom" => "2020-01-01" } }
      allow(SharedAudits).to receive(:eol_data).with("foo", "1").and_return(eol_data)
      fa = eol_auditor

      fa.audit_eol
      expect(fa.problems.map { |problem| problem[:message] })
        .to match([%r{\AProduct is EOL since 2020-01-01, see .*https://endoflife\.date/foo}])
    end

    it "looks up a versioned formula by its unversioned name and its major and minor version" do
      allow(SharedAudits).to receive(:eol_data).with("foo", "1").and_return(nil)
      allow(SharedAudits).to receive(:eol_data).with("foo", "1.2").and_return({ "result" => { "isEol" => true } })
      fa = eol_auditor("foo@1.2")

      fa.audit_eol
      expect(fa.problems.map { |problem| problem[:message] })
        .to match([%r{\AProduct is EOL, see .*https://endoflife\.date/foo}])
    end

    it "accepts a product that is still supported" do
      allow(SharedAudits).to receive(:eol_data).and_return({ "result" => { "isEol" => false } })
      fa = eol_auditor

      fa.audit_eol
      expect(fa.problems).to be_empty
    end

    test_each([
      ["offline", { online: false }],
      ["for formulae outside homebrew/core", { core_tap: false }],
      ["for deprecated formulae", { stanza: 'deprecate! date: "2020-01-01", because: :unmaintained' }],
      ["for formulae on the blocklist", { tap_audit_exceptions: { eol_date_blocklist: ["foo"] } }],
    ]) do |condition, options|
      it "does not look up end-of-life data #{condition}" do
        expect(SharedAudits).not_to receive(:eol_data)

        eol_auditor(**options).audit_eol
      end
    end
  end

  describe "#audit_disabled_bottle" do
    let(:disable) { 'disable! date: "2020-01-01", because: :unmaintained' }
    let(:bottle) { %Q(bottle do\n    sha256 cellar: :any, arm64_sequoia: "#{"a" * 64}"\n  end) }
    let(:auditor) do
      formula_auditor("foo", <<~RUBY).tap do |fa|
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          revision 1
          #{bottle}
          #{disable}
        end
      RUBY
        allow(fa.formula).to receive(:tap).and_return(instance_double(Tap, git?: true, path: mktmpdir))
        allow(FormulaVersions).to receive(:new).and_return(
          instance_double(FormulaVersions, formula_at_revision: PkgVersion.parse(base_pkg_version)),
        )
        fa.audit_disabled_bottle
      end
    end
    let(:base_pkg_version) { "1.0" }

    it "requires a disabled formula to drop its bottle block when its revision changes" do
      expect(auditor.problems.first[:message]).to match(/remove the bottle block .* \(from 1\.0 to 1\.0_1\)/)
    end

    context "when the version and revision are unchanged" do
      let(:base_pkg_version) { "1.0_1" }

      it "accepts the bottle block of a disabled formula" do
        expect(auditor.problems).to be_empty
      end
    end

    context "when the version changes to one that compares equal" do
      let(:base_pkg_version) { "1.0.0_1" }

      it "requires the bottle block to be dropped, as bottle filenames contain the version" do
        expect(auditor.problems.first&.fetch(:message)).to include("from 1.0.0_1 to 1.0_1")
      end
    end

    context "when the formula has no bottle block" do
      let(:bottle) { "" }

      it "accepts a changed revision" do
        expect(auditor.problems).to be_empty
      end
    end

    context "when the formula is not disabled" do
      let(:disable) { "" }

      it "accepts a changed revision, as CI rebuilds its bottles" do
        expect(auditor.problems).to be_empty
      end
    end
  end

  describe "#audit_deprecate_disable" do
    specify "it warns when deprecate/disable reason is invalid" do
      fa = formula_auditor "foo", <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"

        deprecate! date: "2021-01-01", because: :foobar
        end
      RUBY

      mkdir_p fa.formula.prefix
      fa.audit_deprecate_disable
      expect(fa.problems.first[:message])
        .to match("foobar is not a valid deprecate! or disable! reason")
    end

    specify "it does not warn when deprecate/disable reason is valid" do
      fa = formula_auditor "foo", <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"

        deprecate! date: "2021-01-01", because: :repo_archived
        end
      RUBY

      mkdir_p fa.formula.prefix
      fa.audit_deprecate_disable
      expect(fa.problems).to be_empty
    end

    test_each([
      ["deprecation", :foobar, :repo_archived, "2021-01-01"],
      ["disable", :repo_archived, :foobar, "2021-01-01"],
      ["scheduled disable", :repo_archived, :foobar, (Date.today + 1).to_s],
    ]) do |stanza, deprecate_reason, disable_reason, disable_date|
      specify "it checks the #{stanza} reason when both stanzas are present" do
        fa = formula_auditor "foo", <<~RUBY
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tgz"

          deprecate! date: "2020-01-01", because: :#{deprecate_reason}
          disable! date: "#{disable_date}", because: :#{disable_reason}
          end
        RUBY

        mkdir_p fa.formula.prefix
        fa.audit_deprecate_disable
        expect(fa.problems.map { |problem| problem[:message] })
          .to include("foobar is not a valid deprecate! or disable! reason")
      end
    end
  end

  describe "#audit_gcc_dependency" do
    let(:formula_text) do
      <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          homepage "https://brew.sh"

          on_linux do
            depends_on "gcc"
          end
        end
      RUBY
    end

    context "when running on macOS" do
      before do
        allow(Homebrew::SimulateSystem).to receive(:simulating_or_running_on_linux?).and_return(false)
      end

      it "skips the audit" do
        fa = formula_auditor "foo", formula_text, new_formula: false, core_tap: true
        fa.audit_gcc_dependency
        expect(fa.problems).to be_empty
      end
    end

    context "when running on Linux" do
      around do |example|
        Homebrew::SimulateSystem.with os: :linux do
          example.run
        end
      end

      it "detects a Linux-only GCC dependency" do
        fa = formula_auditor "foo", formula_text, new_formula: false, core_tap: true
        fa.audit_gcc_dependency
        expect(fa.problems.first[:message])
          .to match "Formulae in homebrew/core should not have a Linux-only dependency on GCC"
      end

      it "allows a Linux-only GCC dependency when formula has an audit exception" do
        tap_audit_exceptions = { linux_only_gcc_dependency_allowlist: ["foo"] }
        fa = formula_auditor("foo", formula_text, new_formula: false, core_tap: true, tap_audit_exceptions:)
        fa.audit_gcc_dependency
        expect(fa.problems).to be_empty
      end

      it "allows a Linux-only GCC dependency when implicit" do
        fa = formula_auditor "foo", formula_text, new_formula: false, core_tap: true
        allow(fa.formula).to receive(:deps).and_return([Dependency.new("gcc", [:implicit])])
        fa.audit_gcc_dependency
        expect(fa.problems).to be_empty
      end

      it "allows a Linux-only GCC dependency in a non-core tap" do
        fa = formula_auditor "foo", formula_text, new_formula: false, core_tap: false
        fa.audit_gcc_dependency
        expect(fa.problems).to be_empty
      end

      it "allows a non-OS-specific GCC dependency" do
        fa = formula_auditor "foo", <<~RUBY, new_formula: false, core_tap: true
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tgz"
            homepage "https://brew.sh"

            depends_on "gcc"
          end
        RUBY
        fa.audit_gcc_dependency
        expect(fa.problems).to be_empty
      end
    end
  end
end
