# typed: true
# frozen_string_literal: true

require "rubocops/urls"

RSpec.describe RuboCop::Cop::FormulaAudit::Urls, :config do
  context "when auditing URLs" do
    offense_list = [{
      "url" => "https://ftp.gnu.org/gnu/lightning/lightning-2.1.0.tar.gz",
      "msg" => "https://ftp.gnu.org/gnu/lightning/lightning-2.1.0.tar.gz should be: " \
               "https://ftpmirror.gnu.org/lightning/lightning-2.1.0.tar.gz",
      "col" => 2,
    }, {
      "url" => "https://fossies.org/linux/privat/monit-5.23.0.tar.gz",
      "msg" => "Please don't use \"fossies.org\" in the `url` (using as a mirror is fine)",
      "col" => 2,
    }, {
      "url" => "http://tools.ietf.org/tools/rfcmarkup/rfcmarkup-1.119.tgz",
      "msg" => "Please use https:// for http://tools.ietf.org/tools/rfcmarkup/rfcmarkup-1.119.tgz",
      "col" => 2,
    }, {
      "url" => "http://code.google.com/p/foo/downloads/foo-1.0.tar.gz",
      "msg" => "Please use https:// for http://code.google.com/p/foo/downloads/foo-1.0.tar.gz",
      "col" => 2,
    }, {
      "url" => "https://apache.org/dyn/closer.cgi?path=/apr/apr-1.7.0.tar.bz2",
      "msg" => "https://apache.org/dyn/closer.cgi?path=/apr/apr-1.7.0.tar.bz2 should be: " \
               "https://www.apache.org/dyn/closer.lua?path=apr/apr-1.7.0.tar.bz2",
      "col" => 2,
    }, {
      "url" => "http://search.mcpan.org/CPAN/authors/id/Z/ZE/ZEFRAM/Perl4-CoreLibs-0.003.tar.gz",
      "msg" => "http://search.mcpan.org/CPAN/authors/id/Z/ZE/ZEFRAM/Perl4-CoreLibs-0.003.tar.gz should be: " \
               "https://cpan.metacpan.org/authors/id/Z/ZE/ZEFRAM/Perl4-CoreLibs-0.003.tar.gz",
      "col" => 2,
    }, {
      "url" => "http://ftp.gnome.org/pub/GNOME/binaries/mac/banshee/banshee-2.macosx.intel.dmg",
      "msg" => "http://ftp.gnome.org/pub/GNOME/binaries/mac/banshee/banshee-2.macosx.intel.dmg should be: " \
               "https://download.gnome.org/binaries/mac/banshee/banshee-2.macosx.intel.dmg",
      "col" => 2,
    }, {
      "url" => "git://anonscm.debian.org/users/foo/foostrap.git",
      "msg" => "git://anonscm.debian.org/users/foo/foostrap.git should be: " \
               "https://anonscm.debian.org/git/users/foo/foostrap.git",
      "col" => 2,
    }, {
      "url" => "ftp://ftp.mirrorservice.org/foo-1.tar.gz",
      "msg" => "Please use https:// for ftp://ftp.mirrorservice.org/foo-1.tar.gz",
      "col" => 2,
    }, {
      "url" => "ftp://ftp.cpan.org/pub/CPAN/foo-1.tar.gz",
      "msg" => "ftp://ftp.cpan.org/pub/CPAN/foo-1.tar.gz should be: http://search.cpan.org/CPAN/foo-1.tar.gz",
      "col" => 2,
    }, {
      "url" => "http://sourceforge.net/projects/something/files/Something-1.2.3.dmg",
      "msg" => "Use \"https://downloads.sourceforge.net\" to get geolocation (`url` is " \
               "http://sourceforge.net/projects/something/files/Something-1.2.3.dmg).",
      "col" => 2,
    }, {
      "url" => "https://downloads.sourceforge.net/project/foo/download",
      "msg" => "Don't use \"/download\" in SourceForge URLs (`url` is " \
               "https://downloads.sourceforge.net/project/foo/download).",
      "col" => 2,
    }, {
      "url" => "https://sourceforge.net/project/foo",
      "msg" => "Use \"https://downloads.sourceforge.net\" to get geolocation (`url` is " \
               "https://sourceforge.net/project/foo).",
      "col" => 2,
    }, {
      "url" => "http://prdownloads.sourceforge.net/foo/foo-1.tar.gz",
      "msg" => "Don't use \"prdownloads\" in SourceForge URLs (`url` is " \
               "http://prdownloads.sourceforge.net/foo/foo-1.tar.gz).",
      "col" => 2,
    }, {
      "url" => "http://foo.dl.sourceforge.net/sourceforge/foozip/foozip_1.0.tar.bz2",
      "msg" => "Don't use specific \"dl\" mirrors in SourceForge URLs (`url` is " \
               "http://foo.dl.sourceforge.net/sourceforge/foozip/foozip_1.0.tar.bz2).",
      "col" => 2,
    }, {
      "url" => "http://downloads.sourceforge.net/project/foo/foo/2/foo-2.zip",
      "msg" => "Please use https:// for http://downloads.sourceforge.net/project/foo/foo/2/foo-2.zip",
      "col" => 2,
    }, {
      "url" => "https://downloads.sourceforge.net/project/foo/foo-1.0.tar.gz?use_mirror=autoselect",
      "msg" => "Don't use \"?use_mirror\" in SourceForge URLs (`url` is " \
               "https://downloads.sourceforge.net/project/foo/foo-1.0.tar.gz?use_mirror=autoselect).",
      "col" => 2,
    }, {
      "url" => "https://downloads.sf.net/project/foo/foo-1.0.tar.gz",
      "msg" => "Use \"https://downloads.sourceforge.net\" instead of \"downloads.sf.net\" (`url` is " \
               "https://downloads.sf.net/project/foo/foo-1.0.tar.gz)",
      "col" => 2,
    }, {
      "url" => "http://http.debian.net/debian/dists/foo/",
      "msg" => <<~EOS,
        Please use a secure mirror for Debian URLs.
        We recommend:
          https://deb.debian.org/debian/dists/foo/
      EOS
      "col" => 2,
    }, {
      "url" => "https://mirrors.kernel.org/debian/pool/main/n/nc6/foo.tar.gz",
      "msg" => "Please use " \
               "https://deb.debian.org/debian/ for " \
               "https://mirrors.kernel.org/debian/pool/main/n/nc6/foo.tar.gz",
      "col" => 2,
    }, {
      "url" => "https://mirrors.ocf.berkeley.edu/debian/pool/main/m/mkcue/foo.tar.gz",
      "msg" => "Please use " \
               "https://deb.debian.org/debian/ for " \
               "https://mirrors.ocf.berkeley.edu/debian/pool/main/m/mkcue/foo.tar.gz",
      "col" => 2,
    }, {
      "url" => "https://mirrorservice.org/sites/ftp.debian.org/debian/pool/main/n/netris/foo.tar.gz",
      "msg" => "Please use " \
               "https://deb.debian.org/debian/ for " \
               "https://mirrorservice.org/sites/ftp.debian.org/debian/pool/main/n/netris/foo.tar.gz",
      "col" => 2,
    }, {
      "url" => "https://www.mirrorservice.org/sites/ftp.debian.org/debian/pool/main/n/netris/foo.tar.gz",
      "msg" => "Please use " \
               "https://deb.debian.org/debian/ for " \
               "https://www.mirrorservice.org/sites/ftp.debian.org/debian/pool/main/n/netris/foo.tar.gz",
      "col" => 2,
    }, {
      "url" => "git://github.com/foo.git",
      "msg" => "Please use https:// for git://github.com/foo.git",
      "col" => 2,
    }, {
      "url" => "http://github.com/foo/foo5.git",
      "msg" => "Please use https:// for http://github.com/foo/foo5.git",
      "col" => 2,
    }, {
      "url" => "https://github.com/foo/foobar/archive/main.zip",
      "msg" => "Use versioned rather than branch tarballs for stable checksums.",
      "col" => 2,
    }, {
      "url" => "https://github.com/foo/bar/tarball/v1.2.3",
      "msg" => "Use /archive/ URLs for GitHub tarballs (`url` is https://github.com/foo/bar/tarball/v1.2.3).",
      "col" => 2,
    }, {
      "url" => "https://github.com/foo/bar/archive/v1.2.3.tar.gz",
      "msg" => "Use \"refs/tags/v1.2.3\" or \"refs/heads/v1.2.3\" for GitHub references (`url` is " \
               "https://github.com/foo/bar/archive/v1.2.3.tar.gz).",
      "col" => 2,
    }, {
      "url" => "https://codeload.github.com/foo/bar/tar.gz/v0.1.1",
      "msg" => <<~EOS,
        Use GitHub archive URLs:
          https://github.com/foo/bar/archive/v0.1.1.tar.gz
        Rather than codeload:
          https://codeload.github.com/foo/bar/tar.gz/v0.1.1
      EOS
      "col" => 2,
    }, {
      "url" => "https://central.maven.org/maven2/com/bar/foo/1.1/foo-1.1.jar",
      "msg" => "https://central.maven.org/maven2/com/bar/foo/1.1/foo-1.1.jar should be: " \
               "https://search.maven.org/remotecontent?filepath=com/bar/foo/1.1/foo-1.1.jar",
      "col" => 2,
    }, {
      "url"         => "https://brew.sh/example-darwin.x86_64.tar.gz",
      "msg"         => "https://brew.sh/example-darwin.x86_64.tar.gz looks like a binary package, " \
                       "not a source archive; homebrew/core is source-only.",
      "col"         => 2,
      "formula_tap" => "homebrew-core",
    }, {
      "url"         => "https://brew.sh/example-darwin.amd64.tar.gz",
      "msg"         => "https://brew.sh/example-darwin.amd64.tar.gz looks like a binary package, " \
                       "not a source archive; homebrew/core is source-only.",
      "col"         => 2,
      "formula_tap" => "homebrew-core",
    }, {
      "url"         => "https://github.com/foo/bar/archive/refs/tags/darwin.tar.gz",
      "msg"         => "https://github.com/foo/bar/archive/refs/tags/darwin.tar.gz looks like a binary package, " \
                       "not a source archive; homebrew/core is source-only.",
      "col"         => 2,
      "formula_tap" => "homebrew-core",
    }, {
      "url" => "cvs://brew.sh/foo/bar",
      "msg" => "Use of the \"cvs://\" scheme is deprecated, pass `using: :cvs` instead",
      "col" => 2,
    }, {
      "url" => "bzr://brew.sh/foo/bar",
      "msg" => "Use of the \"bzr://\" scheme is deprecated, use Git or a stable archive URL instead",
      "col" => 2,
    }, {
      "url" => "hg://brew.sh/foo/bar",
      "msg" => "Use of the \"hg://\" scheme is deprecated, pass `using: :hg` instead",
      "col" => 2,
    }, {
      "url" => "fossil://brew.sh/foo/bar",
      "msg" => "Use of the \"fossil://\" scheme is deprecated, pass `using: :fossil` instead",
      "col" => 2,
    }, {
      "url" => "svn+http://brew.sh/foo/bar",
      "msg" => "Use of the \"svn+http://\" scheme is deprecated, pass `using: :svn` instead",
      "col" => 2,
    }, {
      "url" => "https://🫠.sh/foo/bar",
      "msg" => "Please use the ASCII (Punycode-encoded host, URL-encoded path and query) version of https://🫠.sh/foo/bar.",
      "col" => 2,
    }, {
      "url" => "https://ßreｗ.sh/foo/bar",
      "msg" => "Please use the ASCII (Punycode-encoded host, URL-encoded path and query) version of https://ßreｗ.sh/foo/bar.",
      "col" => 2,
    }]

    test_each(offense_list) do |offense_info|
      it "reports an offence for #{offense_info.fetch("url")}" do
        allow_any_instance_of(RuboCop::Cop::FormulaCop).to receive(:formula_tap)
                                                       .and_return(offense_info["formula_tap"])
        source = <<~RUBY
          class Foo < Formula
            desc "foo"
            url "#{offense_info["url"]}"
          end
        RUBY
        expect(inspect_source(source).last).to have_attributes({
          message: offense_info.fetch("msg"),
          severity: eq(:convention), line: 3, column: offense_info.fetch("col")
        })
      end
    end

    it "reports an offense for GitHub repositories with git:// prefix" do
      expect_offense(<<~RUBY)
        class Foo < Formula
          desc "foo"
          url "https://foo.com"

          stable do
            url "git://github.com/foo.git",
            ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Please use https:// for git://github.com/foo.git
                :tag => "v1.0.1",
                :revision => "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
            version "1.0.1"
          end
        end
      RUBY
    end

    it "reports an offense if `url` is the same as `mirror`" do
      expect_offense(<<~RUBY)
        class Foo < Formula
          desc "foo"
          url "https://ftpmirror.fnu.org/foo/foo-1.0.tar.gz"
          mirror "https://ftpmirror.fnu.org/foo/foo-1.0.tar.gz"
          ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ URL should not be duplicated as a mirror: https://ftpmirror.fnu.org/foo/foo-1.0.tar.gz
        end
      RUBY
    end

    it "reports an offense for an Apache closer `mirror`" do
      expect_offense(<<~RUBY)
        class Foo < Formula
          desc "foo"
          url "https://brew.sh/apr-1.7.6.tar.bz2"
          mirror "https://www.apache.org/dyn/closer.lua?path=apr/apr-1.7.6.tar.bz2"
          ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ https://www.apache.org/dyn/closer.lua?path=apr/apr-1.7.6.tar.bz2 should be: https://archive.apache.org/dist/apr/apr-1.7.6.tar.bz2
        end
      RUBY
    end

    it "reports no offenses for a plain HTTP `mirror` listed after its HTTPS `url`" do
      expect_no_offenses(<<~RUBY)
        class Foo < Formula
          desc "foo"
          url "https://ftpmirror.gnu.org/foo/foo-1.0.tar.gz"
          mirror "http://ftpmirror.gnu.org/foo/foo-1.0.tar.gz"
        end
      RUBY
    end

    it "does not report offenses that are skipped for `livecheck` block URLs" do
      source = <<~RUBY
        class Foo < Formula
          desc "foo"
          url "https://brew.sh/test-0.0.1.tgz"

          # This URL will trigger the 'Use "https://downloads.sourceforge.net"
          # to get geolocation' cop unless it's skipped for the `livecheck`
          # block URL.
          livecheck do
            url "https://sourceforge.net/projects/homebrew/rss?path=/brew"
          end

          resource "foo" do
            url "https://brew.sh/foo-1.0.tar.gz"

            # This URL will trigger the 'Use "https://downloads.sourceforge.net"
            # to get geolocation' cop unless it's skipped for all `livecheck`
            # block URLs (not just the main `livecheck` block).
            livecheck do
              url "https://sourceforge.net/projects/homebrew/rss?path=/resource"
            end
          end

          resource "livecheck-url-symbol" do
            url "https://brew.sh/livecheck-url-no-argument-1.0.tar.gz"

            # URL symbols shouldn't be checked..
            livecheck do
              url :url
            end
          end

          resource "livecheck-no-url" do
            url "https://brew.sh/livecheck-no-url-1.0.tar.gz"

            # No URL is present when `skip` is used.
            livecheck do
              skip "No version information available"
            end
          end

          resource "livecheck-url-no-arg" do
            url "https://brew.sh/livecheck-url-no-arg-1.0.tar.gz"

            # This shouldn't ever happen but this is simply to exercise a guard.
            livecheck do
              url
            end
          end
        end
      RUBY

      expect(inspect_source(source)).to eq([])
    end

    it "does not report an offense based on the username or repo name of a GitHub URL" do
      source = <<~RUBY
        class Foo < Formula
          desc "foo"
          url "https://github.com/scriptingosx/cool-darwin-app/archive/refs/tags/v0.1.1.tar.gz"
        end
      RUBY

      expect(inspect_source(source)).to eq([])
    end
  end

  context "when auditing Apache URLs" do
    shared_examples "offense" do |url|
      it "registers an offense and corrects" do
        expected_url = "https://www.apache.org/dyn/closer.lua?path=apr/apr-1.7.6.tar.bz2"
        message = "#{url} should be: #{expected_url}"

        carets = "^" * url.size
        expect_offense(<<~RUBY, url:, message:)
          class Foo < Formula
            desc "foo"
            url "#{url}"
            ^^^^^#{carets}^ #{message}
          end
        RUBY

        expect_correction(<<~RUBY)
          class Foo < Formula
            desc "foo"
            url "#{expected_url}"
          end
        RUBY
      end
    end

    it_behaves_like "offense", "https://dist.apache.org/repos/dist/release/apr/apr-1.7.6.tar.bz2"
    it_behaves_like "offense", "https://dlcdn.apache.org/apr/apr-1.7.6.tar.bz2"
    it_behaves_like "offense", "https://downloads.apache.org/apr/apr-1.7.6.tar.bz2"
    it_behaves_like "offense", "https://www.apache.org/dyn/closer.cgi?path=/apr/apr-1.7.6.tar.bz2"
    it_behaves_like "offense", "https://www.apache.org/dyn/mirrors.cgi?path=apr/apr-1.7.6.tar.bz2"
    it_behaves_like "offense", "https://www.apache.org/dyn/mirrors.cgi?filename=/apr/apr-1.7.6.tar.bz2"
    it_behaves_like "offense",
                    "https://www.apache.org/dyn/mirrors/mirrors.cgi?action=download&filename=apr/apr-1.7.6.tar.bz2"
  end
end
