# typed: true
# frozen_string_literal: true

require "rubocops/patches"

RSpec.describe RuboCop::Cop::FormulaAudit::Patches do
  subject(:cop) { described_class.new }

  def expect_offense_hash(message:, severity:, line:, column:, source:)
    [{ message:, severity:, line:, column:, source: }]
  end

  context "when auditing legacy patches" do
    it "reports no offenses if there is no legacy patch" do
      expect_no_offenses(<<~RUBY)
        class Foo < Formula
          url 'https://brew.sh/foo-1.0.tgz'
        end
      RUBY
    end

    it "reports an offense if `def patches` is present" do
      expect_offense(<<~RUBY)
        class Foo < Formula
          homepage "ftp://brew.sh/foo"
          url "https://brew.sh/foo-1.0.tgz"
          def patches
          ^^^^^^^^^^^ FormulaAudit/Patches: Use the `patch` DSL instead of defining a `patches` method
            DATA
          end
        end
      RUBY
    end

    it "reports an offense for various patch URLs" do
      patch_urls = [
        "https://raw.github.com/mogaal/sendemail",
        "https://mirrors.ustc.edu.cn/macports/trunk/",
        "https://patch-diff.githubusercontent.com/raw/foo/foo-bar/pull/100.patch",
        "https://github.com/dlang/dub/commit/2c916b1a7999a050ac4970c3415ff8f91cd487aa.patch",
        "https://bitbucket.org/multicoreware/x265_git/commits/b354c009a60bcd6d7fc04014e200a1ee9c45c167/raw",
      ]
      patch_urls.each do |patch_url|
        source = <<~RUBY
          class Foo < Formula
            homepage "ftp://brew.sh/foo"
            url "https://brew.sh/foo-1.0.tgz"
            def patches
              "#{patch_url}"
            end
          end
        RUBY

        expected_offense = if patch_url.include?("/raw.github.com/")
          expect_offense_hash(message: <<~EOS.chomp, severity: :convention, line: 5, column: 4, source:)
            FormulaAudit/Patches: GitHub/Gist patches should specify a revision: #{patch_url}
          EOS
        elsif patch_url.include?("macports/trunk")
          expect_offense_hash(message: <<~EOS.chomp, severity: :convention, line: 5, column: 4, source:)
            FormulaAudit/Patches: MacPorts patches should specify a revision instead of trunk: #{patch_url}
          EOS
        elsif patch_url.match?(%r{
          https?://patch-diff\.githubusercontent\.com/raw/.+/.+/pull/.+\.(?:diff|patch)
        }x)
          expect_offense_hash(message: <<~EOS.chomp, severity: :convention, line: 5, column: 4, source:)
            FormulaAudit/Patches: Use a commit hash URL rather than patch-diff: #{patch_url}
          EOS
        elsif patch_url.match?(%r{https?://github\.com/.+/.+/(?:commit|pull)/[a-fA-F0-9]*.(?:patch|diff)})
          expect_offense_hash(message: <<~EOS.chomp, severity: :convention, line: 5, column: 4, source:)
            FormulaAudit/Patches: GitHub patches should use the full_index parameter: #{patch_url}?full_index=1
          EOS
        elsif patch_url.start_with?("https://bitbucket.org/")
          commit = "b354c009a60bcd6d7fc04014e200a1ee9c45c167"
          fixed_url = "https://api.bitbucket.org/2.0/repositories/multicoreware/x265_git/diff/#{commit}"
          expect_offense_hash(message: <<~EOS.chomp, severity: :convention, line: 5, column: 4, source:)
            FormulaAudit/Patches: Bitbucket patches should use the API URL: #{fixed_url}
          EOS
        end
        expected_offense.zip([inspect_source(source).last]).each do |expected, actual|
          expect(actual).to have_attributes(
            message:  eq(expected[:message]),
            severity: eq(expected[:severity]),
            line:     eq(expected[:line]),
            column:   eq(expected[:column]),
          )
        end
      end
    end

    it "reports an offense with nested `def patches`" do
      source = <<~RUBY
        class Foo < Formula
          homepage "ftp://brew.sh/foo"
          url "https://brew.sh/foo-1.0.tgz"
          def patches
            files = %w[patch-domain_resolver.c patch-colormask.c patch-trafshow.c patch-trafshow.1 patch-configure]
            {
              :p0 =>
              files.collect{|p| "http://trac.macports.org/export/68507/trunk/dports/net/trafshow/files/\#{p}"}
            }
          end
        end
      RUBY

      expected_offenses = [
        {
          message:  "FormulaAudit/Patches: Use the `patch` DSL instead of defining a `patches` method",
          severity: :convention,
          line:     4,
          column:   2,
          source:,
        }, {
          message:  "FormulaAudit/Patches: Patches from MacPorts Trac should be https://, not http: " \
                    "http://trac.macports.org/export/68507/trunk/dports/net/trafshow/files/",
          severity: :convention,
          line:     8,
          column:   25,
          source:,
        }
      ]

      expected_offenses.zip(inspect_source(source)).each do |expected, actual|
        expect(actual).to have_attributes(
          message:  eq(expected[:message]),
          severity: eq(expected[:severity]),
          line:     eq(expected[:line]),
          column:   eq(expected[:column]),
        )
      end
    end
  end

  context "when auditing inline patches" do
    it "reports no offenses for valid inline patches" do
      expect_no_offenses(<<~RUBY)
        class Foo < Formula
          url 'https://brew.sh/foo-1.0.tgz'
          patch :DATA
        end
        __END__
        patch content here
      RUBY
    end

    it "reports no offenses for valid nested inline patches" do
      expect_no_offenses(<<~RUBY)
        class Foo < Formula
          url 'https://brew.sh/foo-1.0.tgz'
          stable do
            patch :p0, :DATA
          end
        end

        __END__
        patch content here
      RUBY
    end

    it "reports no offenses for __END__ within heredoc" do
      expect_no_offenses(<<~RUBY)
        class Foo < Formula
          url 'https://brew.sh/foo-1.0.tgz'
          not_a_patch = <<-EOS
        __END__
          EOS
        end
      RUBY
    end

    it "reports an offense when DATA is found with no __END__" do
      expect_offense(<<~RUBY)
        class Foo < Formula
          url 'https://brew.sh/foo-1.0.tgz'
          patch :DATA
          ^^^^^^^^^^^ FormulaAudit/Patches: Patch is missing `__END__`
        end
      RUBY
    end

    it "reports and corrects an offense when __END__ is found with no patches" do
      expect_offense(<<~RUBY)
        class Foo < Formula
          url 'https://brew.sh/foo-1.0.tgz'
        end
        __END__
        ^^^^^^^ FormulaAudit/Patches: Patch is missing `patch :DATA`
        patch content here
      RUBY

      expect_correction(<<~RUBY)
        class Foo < Formula
          url 'https://brew.sh/foo-1.0.tgz'
        end
      RUBY
    end

    it "reports and corrects an offense when __END__ is found with only non-DATA patches" do
      expect_offense(<<~RUBY)
        class Foo < Formula
          url 'https://brew.sh/foo-1.0.tgz'
          patch do
            file "Patches/foo.diff"
          end
        end

        __END__
        ^^^^^^^ FormulaAudit/Patches: Patch is missing `patch :DATA`
        patch content here
      RUBY

      expect_correction(<<~RUBY)
        class Foo < Formula
          url 'https://brew.sh/foo-1.0.tgz'
          patch do
            file "Patches/foo.diff"
          end
        end
      RUBY
    end
  end

  context "when auditing external patches" do
    it "reports an offense for various patch URLs" do
      patch_urls = [
        "https://raw.github.com/mogaal/sendemail",
        "https://mirrors.ustc.edu.cn/macports/trunk/",
        "https://patch-diff.githubusercontent.com/raw/foo/foo-bar/pull/100.patch",
        "https://github.com/uber/h3/pull/362.patch?full_index=1",
        "https://gitlab.gnome.org/GNOME/gitg/-/merge_requests/142.diff",
      ]
      patch_urls.each do |patch_url|
        source = <<~RUBY
          class Foo < Formula
            homepage "ftp://brew.sh/foo"
            url "https://brew.sh/foo-1.0.tgz"
            patch do
              url "#{patch_url}"
              sha256 "63376b8fdd6613a91976106d9376069274191860cd58f039b29ff16de1925621"
            end
          end
        RUBY

        expected_offense = if patch_url.include?("/raw.github.com/")
          expect_offense_hash(message: <<~EOS.chomp, severity: :convention, line: 5, column: 8, source:)
            FormulaAudit/Patches: GitHub/Gist patches should specify a revision: #{patch_url}
          EOS
        elsif patch_url.include?("macports/trunk")
          expect_offense_hash(message: <<~EOS.chomp, severity: :convention, line: 5, column: 8, source:)
            FormulaAudit/Patches: MacPorts patches should specify a revision instead of trunk: #{patch_url}
          EOS
        elsif patch_url.match?(%r{https://github.com/[^/]*/[^/]*/pull})
          expect_offense_hash(message: <<~EOS.chomp, severity: :convention, line: 5, column: 8, source:)
            FormulaAudit/Patches: Use a commit hash URL rather than an unstable pull request URL: #{patch_url}
          EOS
        elsif patch_url.match?(%r{.*gitlab.*/merge_request.*})
          expect_offense_hash(message: <<~EOS.chomp, severity: :convention, line: 5, column: 8, source:)
            FormulaAudit/Patches: Use a commit hash URL rather than an unstable merge request URL: #{patch_url}
          EOS
        elsif patch_url.match?(%r{
          https?://patch-diff\.githubusercontent\.com/raw/.+/.+/pull/.+\.(?:diff|patch)
        }x)
          expect_offense_hash(message: <<~EOS.chomp, severity: :convention, line: 5, column: 8, source:)
            FormulaAudit/Patches: Use a commit hash URL rather than patch-diff: #{patch_url}
          EOS
        end
        expected_offense.zip([inspect_source(source).last]).each do |expected, actual|
          expect(actual).to have_attributes(
            message:  eq(expected[:message]),
            severity: eq(expected[:severity]),
            line:     eq(expected[:line]),
            column:   eq(expected[:column]),
          )
        end
      end
    end
  end

  context "when auditing local file patches" do
    it "reports no offenses for local file patches" do
      expect_no_offenses(<<~RUBY)
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          patch do
            file "Patches/foo.diff"
          end
        end
      RUBY
    end
  end

  context "when auditing external patches with corrector" do
    it "corrects Bitbucket patch URLs to use API format" do
      expect_offense(<<~RUBY)
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          patch do
            url "https://bitbucket.org/multicoreware/x265_git/commits/b354c009a60bcd6d7fc04014e200a1ee9c45c167/raw"
                ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ FormulaAudit/Patches: Bitbucket patches should use the API URL: https://api.bitbucket.org/2.0/repositories/multicoreware/x265_git/diff/b354c009a60bcd6d7fc04014e200a1ee9c45c167
            sha256 "63376b8fdd6613a91976106d9376069274191860cd58f039b29ff16de1925621"
          end
        end
      RUBY

      expect_correction(<<~RUBY)
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          patch do
            url "https://api.bitbucket.org/2.0/repositories/multicoreware/x265_git/diff/b354c009a60bcd6d7fc04014e200a1ee9c45c167"
            sha256 ""
          end
        end
      RUBY
    end

    it "corrects HTTP MacPorts Trac URLs to HTTPS" do
      expect_offense(<<~RUBY)
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          patch do
            url "http://trac.macports.org/export/102865/trunk/dports/mail/uudeview/files/inews.c.patch"
                ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ FormulaAudit/Patches: Patches from MacPorts Trac should be https://, not http: http://trac.macports.org/export/102865/trunk/dports/mail/uudeview/files/inews.c.patch
            sha256 "63376b8fdd6613a91976106d9376069274191860cd58f039b29ff16de1925621"
          end
        end
      RUBY

      expect_correction(<<~RUBY)
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          patch do
            url "https://trac.macports.org/export/102865/trunk/dports/mail/uudeview/files/inews.c.patch"
            sha256 "63376b8fdd6613a91976106d9376069274191860cd58f039b29ff16de1925621"
          end
        end
      RUBY
    end

    it "corrects HTTP Debian bug URLs to HTTPS" do
      expect_offense(<<~RUBY)
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          patch do
            url "http://bugs.debian.org/cgi-bin/bugreport.cgi?msg=5;filename=patch-libunac1.txt;att=1;bug=623340"
                ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ FormulaAudit/Patches: Patches from Debian should be https://, not http: http://bugs.debian.org/cgi-bin/bugreport.cgi?msg=5;filename=patch-libunac1.txt;att=1;bug=623340
            sha256 "63376b8fdd6613a91976106d9376069274191860cd58f039b29ff16de1925621"
          end
        end
      RUBY

      expect_correction(<<~RUBY)
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          patch do
            url "https://bugs.debian.org/cgi-bin/bugreport.cgi?msg=5;filename=patch-libunac1.txt;att=1;bug=623340"
            sha256 "63376b8fdd6613a91976106d9376069274191860cd58f039b29ff16de1925621"
          end
        end
      RUBY
    end

    it "corrects GitHub commit URLs from .diff to .patch" do
      expect_offense(<<~RUBY)
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          patch do
            url "https://github.com/michaeldv/pit/commit/f64978d.diff"
                ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ FormulaAudit/Patches: GitHub patches should end with .patch, not .diff: https://github.com/michaeldv/pit/commit/f64978d.diff
            sha256 "63376b8fdd6613a91976106d9376069274191860cd58f039b29ff16de1925621"
          end
        end
      RUBY

      expect_correction(<<~RUBY)
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          patch do
            url "https://github.com/michaeldv/pit/commit/f64978d.patch?full_index=1"
            sha256 ""
          end
        end
      RUBY
    end

    it "corrects GitLab commit URLs from .patch to .diff" do
      expect_offense(<<~RUBY)
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          patch do
            url "https://gitlab.com/inkscape/lib2geom/-/commit/0b8b4c26b4a.patch"
                ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ FormulaAudit/Patches: GitLab patches should end with .diff, not .patch: https://gitlab.com/inkscape/lib2geom/-/commit/0b8b4c26b4a.patch
            sha256 "63376b8fdd6613a91976106d9376069274191860cd58f039b29ff16de1925621"
          end
        end
      RUBY

      expect_correction(<<~RUBY)
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          patch do
            url "https://gitlab.com/inkscape/lib2geom/-/commit/0b8b4c26b4a.diff"
            sha256 ""
          end
        end
      RUBY
    end

    it "corrects GitHub patch URLs to add full_index parameter" do
      expect_offense(<<~RUBY)
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          patch do
            url "https://github.com/foo/bar/commit/abc123.patch"
                ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ FormulaAudit/Patches: GitHub patches should use the full_index parameter: https://github.com/foo/bar/commit/abc123.patch?full_index=1
            sha256 "63376b8fdd6613a91976106d9376069274191860cd58f039b29ff16de1925621"
          end
        end
      RUBY

      expect_correction(<<~RUBY)
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          patch do
            url "https://github.com/foo/bar/commit/abc123.patch?full_index=1"
            sha256 ""
          end
        end
      RUBY
    end

    it "corrects GitHub URLs with 'diff' in the path" do
      expect_offense(<<~RUBY)
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          patch do
            url "https://github.com/diff-tool/diff-utils/commit/abc123.diff"
                ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ FormulaAudit/Patches: GitHub patches should end with .patch, not .diff: https://github.com/diff-tool/diff-utils/commit/abc123.diff
            sha256 "63376b8fdd6613a91976106d9376069274191860cd58f039b29ff16de1925621"
          end
        end
      RUBY

      expect_correction(<<~RUBY)
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          patch do
            url "https://github.com/diff-tool/diff-utils/commit/abc123.patch?full_index=1"
            sha256 ""
          end
        end
      RUBY
    end

    it "corrects GitLab URLs with 'patch' in the path" do
      expect_offense(<<~RUBY)
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          patch do
            url "https://gitlab.com/patch-tool/patch-utils/-/commit/abc123.patch"
                ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ FormulaAudit/Patches: GitLab patches should end with .diff, not .patch: https://gitlab.com/patch-tool/patch-utils/-/commit/abc123.patch
            sha256 "63376b8fdd6613a91976106d9376069274191860cd58f039b29ff16de1925621"
          end
        end
      RUBY

      expect_correction(<<~RUBY)
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          patch do
            url "https://gitlab.com/patch-tool/patch-utils/-/commit/abc123.diff"
            sha256 ""
          end
        end
      RUBY
    end

    it "corrects GitHub URLs without sha256 field (e.g. with on_linux block)" do
      expect_offense(<<~RUBY)
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          patch :p2 do
            on_linux do
              url "https://github.com/foo/bar/commit/abc123.diff"
                  ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ FormulaAudit/Patches: GitHub patches should end with .patch, not .diff: https://github.com/foo/bar/commit/abc123.diff
              directory "gl"
            end
          end
        end
      RUBY

      expect_correction(<<~RUBY)
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          patch :p2 do
            on_linux do
              url "https://github.com/foo/bar/commit/abc123.patch?full_index=1"
              directory "gl"
            end
          end
        end
      RUBY
    end
  end

  context "when auditing patch resolves" do
    it "reports no offenses for CVE ids, GHSA ids, OSV ids and issue URLs" do
      expect_no_offenses(<<~RUBY)
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          patch do
            url "https://brew.sh/foo.diff"
            sha256 "63376b8fdd6613a91976106d9376069274191860cd58f039b29ff16de1925621"
            resolves "CVE-2024-1234", "GHSA-xr7r-f8xq-vfvv", "OSV-2023-298", "https://github.com/foo/bar/issues/1"
          end
        end
      RUBY
    end

    it "reports and corrects non-canonical CVE identifiers" do
      expect_offense(<<~RUBY)
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          patch do
            url "https://brew.sh/foo.diff"
            sha256 "63376b8fdd6613a91976106d9376069274191860cd58f039b29ff16de1925621"
            resolves "cve-2024-1234"
                     ^^^^^^^^^^^^^^^ FormulaAudit/Patches: `resolves` should use the canonical CVE format: CVE-2024-1234
          end
        end
      RUBY

      expect_correction(<<~RUBY)
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          patch do
            url "https://brew.sh/foo.diff"
            sha256 "63376b8fdd6613a91976106d9376069274191860cd58f039b29ff16de1925621"
            resolves "CVE-2024-1234"
          end
        end
      RUBY
    end

    it "reports an offense for unrecognised identifiers" do
      expect_offense(<<~RUBY)
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          patch do
            url "https://brew.sh/foo.diff"
            sha256 "63376b8fdd6613a91976106d9376069274191860cd58f039b29ff16de1925621"
            resolves "issue-123"
                     ^^^^^^^^^^^ FormulaAudit/Patches: `resolves` should be a CVE/GHSA/OSV identifier or issue URL, got: "issue-123"
          end
        end
      RUBY
    end

    it "reports an offense for non-string arguments" do
      expect_offense(<<~RUBY)
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          patch do
            url "https://brew.sh/foo.diff"
            sha256 "63376b8fdd6613a91976106d9376069274191860cd58f039b29ff16de1925621"
            resolves :CVE_2024_1234
                     ^^^^^^^^^^^^^^ FormulaAudit/Patches: `resolves` should be passed identifier strings (CVE/GHSA/OSV id or issue URL)
          end
        end
      RUBY
    end
  end

  context "when auditing patch type" do
    it "reports no offenses for valid types" do
      expect_no_offenses(<<~RUBY)
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          patch do
            url "https://brew.sh/foo.diff"
            sha256 "63376b8fdd6613a91976106d9376069274191860cd58f039b29ff16de1925621"
            type :backport
          end
        end
      RUBY
    end

    it "reports an offense for invalid types" do
      expect_offense(<<~RUBY)
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          patch do
            url "https://brew.sh/foo.diff"
            sha256 "63376b8fdd6613a91976106d9376069274191860cd58f039b29ff16de1925621"
            type :hotfix
                 ^^^^^^^ FormulaAudit/Patches: Patch `type` should be one of: :unofficial, :backport, :cherry_pick
          end
        end
      RUBY
    end
  end
end
