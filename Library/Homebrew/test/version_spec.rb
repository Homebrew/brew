# typed: true
# frozen_string_literal: true

require "version"

RSpec.describe Version do
  subject(:version) { described_class.new("1.2.3") }

  specify ".formula_optionally_versioned_regex" do
    expect(described_class.formula_optionally_versioned_regex("foo")).to match("foo@1.2")
  end

  describe Version::Token do
    specify do
      expect(described_class.create("foo")).to have_attributes(inspect: '#<Version::StringToken "foo">', to_s: "foo")
    end

    it "can be compared against nil" do
      expect([described_class.create("2"), described_class.create("p194")]).to all(be > nil)
    end

    it "can be compared against `Version::NULL_TOKEN`" do
      expect([described_class.create("2"), described_class.create("p194")]).to all(be > Version::NULL_TOKEN)
    end

    test_each([["2", "2"], ["p194", "p194"], ["1", 1]]) do |input, expected|
      it "compares a token with #{expected.inspect}" do
        expect(described_class.create(input)).to eq(expected)
      end
    end

    it "returns nil when comparing a non-token with <=>" do
      expect(described_class.create("1") <=> Object.new).to be_nil
    end

    it "raises when comparing a non-token with >" do
      expect { described_class.create("1") > Object.new }.to raise_error(ArgumentError)
    end

    it "cannot be created from a string without letters or digits" do
      expect { described_class.create("-") }.to raise_error(RuntimeError, "Cannot find a matching token pattern")
    end

    it "hashes and converts to a float like its value" do
      expect(described_class.create("2")).to have_attributes(hash: 2.hash, to_f: 2.0)
    end

    describe "#to_str" do
      it "implicitly converts token to string" do
        expect(String.try_convert(described_class.create("foo"))).not_to be_nil
      end
    end
  end

  describe "#to_s" do
    it "returns a string" do
      expect(version.to_s).to eq "1.2.3"
    end
  end

  describe "#to_str" do
    it "returns a string" do
      expect(version.to_str).to eq "1.2.3"
    end
  end

  it "implicitlys converts to a string" do
    expect(String.try_convert(version)).to eq "1.2.3"
  end

  describe "#to_f" do
    it "returns a float" do
      expect(version.to_f).to eq 1.2
    end
  end

  describe "#to_i" do
    it "returns an integer" do
      expect(version.to_i).to be(1)
    end
  end

  describe "#to_json" do
    it "returns a JSON string" do
      expect(version.to_json).to eq "\"1.2.3\""
    end
  end

  describe "when the version is `NULL`" do
    subject(:null_version) { Version::NULL }

    it "sorts before version 1 and no later than version 0" do
      expect([null_version < described_class.new("1"), null_version > described_class.new("0")]).to eq([true, false])
    end

    it "does not equal itself" do
      expect(null_version.eql?(null_version)).to be(false)
    end

    describe "#to_s" do
      it "returns an empty string" do
        expect(null_version.to_s).to eq ""
      end
    end

    describe "#to_str" do
      it "does not respond to it" do
        expect(null_version).not_to respond_to(:to_str)
      end

      it "raises an error" do
        expect do
          null_version.to_str
        end.to raise_error NoMethodError, "undefined method `to_str` for Version:NULL"
      end
    end

    it "does not implicitly convert to a string" do
      expect(String.try_convert(null_version)).to be_nil
    end

    describe "#to_f" do
      it "returns NaN" do
        expect(null_version.to_f).to be_nan
      end
    end

    describe "#to_json" do
      it "outputs `null`" do
        expect(null_version.to_json).to eq "null"
      end
    end

    describe "#blank?" do
      it "returns true" do
        expect(null_version.blank?).to be true
      end
    end

    describe "#present?" do
      it "returns false" do
        expect(null_version.present?).to be false
      end
    end
  end

  describe "::NULL_TOKEN" do
    subject(:null_version) { Version::NULL_TOKEN }

    specify do
      expect(null_version).to eq(Version::NULL_TOKEN).and have_attributes(inspect: "#<Version::NullToken>")
    end

    it "is equivalent to nil" do
      expect(null_version <=> nil).to eq(0)
    end
  end

  test_each([
    ["0.1", "==", "!=", "0.1.0"],
    ["0.1", "<", ">=", "0.2"],
    ["1.2.3", ">", "<=", "1.2.2"],
    ["1.2.4", "<", ">=", "1.2.4.1"],
    ["1.2.3", ">", "<=", "1.2.3alpha4"],
    ["1.2.3", ">", "<=", "1.2.3beta2"],
    ["1.2.3", ">", "<=", "1.2.3rc3"],
    ["1.2.3", "<", ">=", "1.2.3-p34"],
  ]) do |left, operator, inverse, right|
    it "compares #{left} #{operator} #{right} and rejects the inverse" do
      version = described_class.new(left)
      other = described_class.new(right)
      expect([
        version.public_send(operator, other),
        version.compare(operator, other),
        version.compare(inverse, other),
      ]).to eq([true, true, false])
    end
  end

  test_each([
    # HEAD
    ["HEAD", ">", "1.2.3"],
    ["HEAD-abcdef", ">", "1.2.3"],
    ["1.2.3", "<", "HEAD"],
    ["1.2.3", "<", "HEAD-fedcba"],
    ["HEAD-abcdef", "==", "HEAD-fedcba"],
    ["HEAD", "==", "HEAD-fedcba"],
    # Comparing beta versions
    ["1.2.3beta2", "==", "1.2.3b2"],
    ["1.2.3beta2", "==", "1.2.3B2"],
    ["1.2.3beta2", ">", "1.2.3beta1"],
    ["1.2.3beta2", "<", "1.2.3beta3"],
    ["1.2.3beta2", "<", "1.2.3beta10"],
    ["1.2.3beta2", ">", "1.2.3alpha4"],
    ["1.2.3beta2", "<", "1.2.3rc3"],
    ["1.2.3beta2", "<", "1.2.3"],
    ["1.2.3beta2", "<", "1.2.3-p34"],
    # Comparing RC versions
    ["1.2.3rc3", "==", "1.2.3RC3"],
    ["1.2.3rc3", ">", "1.2.3rc2"],
    ["1.2.3rc3", "<", "1.2.3rc4"],
    ["1.2.3rc3", "<", "1.2.3rc10"],
    ["1.2.3rc3", ">", "1.2.3alpha4"],
    ["1.2.3rc3", ">", "1.2.3beta2"],
    ["1.2.3rc3", "<", "1.2.3"],
    ["1.2.3rc3", "<", "1.2.3-p34"],
    # Comparing patch-level versions
    ["1.2.3-p34", "==", "1.2.3-P34"],
    ["1.2.3-p34", ">", "1.2.3-p33"],
    ["1.2.3-p34", "<", "1.2.3-p35"],
    ["1.2.3-p34", ">", "1.2.3-p9"],
    ["1.2.3-p34", ">", "1.2.3alpha4"],
    ["1.2.3-p34", ">", "1.2.3beta2"],
    ["1.2.3-p34", ">", "1.2.3rc3"],
    ["1.2.3-p34", ">", "1.2.3"],
    # Comparing post-level versions
    ["1.2.3.post34", ">", "1.2.3.post33"],
    ["1.2.3.post34", "<", "1.2.3.post35"],
    ["1.2.3.post34", ">", "1.2.3rc35"],
    ["1.2.3.post34", ">", "1.2.3alpha35"],
    ["1.2.3.post34", ">", "1.2.3beta35"],
    ["1.2.3.post34", ">", "1.2.3"],
    # Comparing unevenly-padded versions
    ["2.1.0-p194", "<", "2.1-p195"],
    ["2.1-p195", ">", "2.1.0-p194"],
    ["2.1-p194", "<", "2.1.0-p195"],
    ["2.1.0-p195", ">", "2.1-p194"],
    ["2-p194", "<", "2.1-p195"],
  ]) do |left, operator, right|
    it "compares #{left} #{operator} #{right}" do
      expect(described_class.new(left).public_send(operator, described_class.new(right))).to be(true)
    end
  end

  it "compares pre-releases and lettered releases in both directions" do
    [
      %w[1alpha 1beta 1 1a],
      %w[1.2.3alpha 1.2.3 1.2.3a],
      %w[1.2.3alpha3 1.2.3alpha4 1.2.3alpha5 1.2.3alpha10],
      %w[1.2.3alpha4 1.2.3beta2 1.2.3rc3 1.2.3 1.2.3-p34],
      %w[1.2.3pre8 1.2.3pre9 1.2.3pre10],
      %w[1.2.3alpha2 1.2.3alpha4 1.2.3beta3 1.2.3beta5 1.2.3pre3 1.2.3rc2 1.2.3 1.2.3-p2],
      %w[1.1.1-pre9 1.1.1 1.1.1a], # OpenSSL
      %w[1.3.9rc1 1.3.9rc2 1.3.9rc3 1.3.9 1.3.9a 1.3.9b 1.3.9c 1.3.9d 1.3.9e], # ProFTPD
      %w[R16 R16a R16A01 R16b R16B-2 R16B01 R16b02 R16B03.0], # Erlang/OTP
    ].each do |versions|
      versions.map { |v| described_class.new(v) }.combination(2) do |older, newer|
        expect([older <=> newer, newer <=> older]).to eq([-1, 1]), "expected #{older} < #{newer}"
      end
    end
  end

  test_each([
    ["1.2.3alpha4", "1.2.3a4"],
    ["1.2.3alpha4", "1.2.3A4"],
    ["1.2.3pre9", "1.2.3PRE9"],
  ]) do |left, right|
    it "treats #{left} and #{right} as equivalent" do
      expect(described_class.new(left)).to eq described_class.new(right)
    end
  end

  it "orders a release with a trailing zero after its release candidate" do
    expect(described_class.new("1.0.0")).to be > described_class.new("1.0rc1")
  end

  it "can be compared against nil" do
    expect(described_class.new("2.1.0-p194")).to be > nil
  end

  it "can be compared against Version::NULL" do
    expect(described_class.new("2.1.0-p194")).to be > Version::NULL
  end

  it "is greater than an empty string" do
    expect(version <=> "").to eq(1)
  end

  it "cannot compare Version::NULL against an empty string" do
    expect(Version::NULL <=> "").to be_nil
  end

  describe "#compare" do
    it "raises for an unknown comparator" do
      expect { version.compare("~>", version) }.to raise_error(ArgumentError, "Unknown comparator: ~>")
    end
  end

  it "can be compared against strings" do
    expect([described_class.new("2.1.0-p194"), described_class.new("1")]).to eq(["2.1.0-p194", 1])
  end

  it "can be compared against tokens" do
    expect([described_class.new("2.1.0-p194"), described_class.new("1")])
      .to match([(be > Version::Token.create("2")), eq(Version::Token.create("1"))])
  end

  it "can be compared against Version::NULL_TOKEN" do
    expect(described_class.new("2.1.0-p194")).to be > Version::NULL_TOKEN
  end

  it "returns nil when comparing a non-version with <=>" do
    expect(described_class.new("1.0") <=> Object.new).to be_nil
  end

  it "raises when comparing a non-version with >" do
    expect { described_class.new("1.0") > Object.new }.to raise_error(ArgumentError)
  end

  specify "erlang versions" do
    versions = %w[R16B R15B03-1 R15B03 R15B02 R15B01 R14B04 R14B03
                  R14B02 R14B01 R14B R13B04 R13B03 R13B02-1].reverse
    expect(versions.sort_by { |v| described_class.new(v) }).to eq(versions)
  end

  test_each([["0.1.0", true], ["0.1.1", false]]) do |other, equal|
    it "compares 0.1.0 and #{other} consistently for hash keys" do
      version = described_class.new("0.1.0")
      other_version = described_class.new(other)
      expect([version.eql?(other_version), version.hash == other_version.hash]).to all(be(equal))
    end
  end

  test_each([
    %w[0.1.0 0.1.0],
    %w[R16B R16B00],
    %w[1.2 1.2.0],
    %w[1.0.0alpha01 1A1],
    %w[HEAD-abcdef HEAD-fedcba],
  ]) do |stored, lookup|
    it "finds #{stored} in a hash using #{lookup}" do
      expect({ described_class.new(stored) => :installed }[described_class.new(lookup)]).to eq(:installed)
    end
  end

  it "distinguishes version keys from string keys" do
    expect(described_class.new("1")).not_to eql("1")
  end

  describe "::new" do
    it "parses a version from a string" do
      expect(described_class.new("1.20")).to have_attributes(head?: be_falsey, to_str: "1.20")
    end

    specify "HEAD with commit" do
      v = described_class.new("HEAD-abcdef")
      expect(v).to have_attributes(commit: "abcdef", to_str: "HEAD-abcdef")
    end

    specify "HEAD without commit" do
      v = described_class.new("HEAD")
      expect(v).to have_attributes(commit: be_nil, to_str: "HEAD")
    end
  end

  describe "#detected_from_url?" do
    it "is false if created explicitly" do
      expect(described_class.new("1.0.0")).not_to be_detected_from_url
    end

    it "is true if the version was detected from a URL" do
      version = described_class.detect("https://example.org/archive-1.0.0.tar.gz")

      expect(version).to eq("1.0.0").and be_detected_from_url
    end
  end

  specify "#head?" do
    v1 = described_class.new("HEAD-abcdef")
    v2 = described_class.new("HEAD")

    expect([v1, v2]).to all(be_head)
  end

  test_each(%w[HEAD-abcdef HEAD]) do |head|
    it "updates the commit of #{head}" do
      version = described_class.new(head)
      version.update_commit("ffffff")
      expect(version).to have_attributes(commit: "ffffff", to_str: "HEAD-ffffff")
    end
  end

  it "removes the commit of a HEAD version" do
    version = described_class.new("HEAD-abcdef")
    version.update_commit(nil)
    expect(version).to have_attributes(commit: nil, to_str: "HEAD")
  end

  describe "#major" do
    test_each(%w[1 1.2 1.2.3 1.2.3alpha 1.2.3alpha4 1.2.3beta4 1.2.3pre4 1.2.3rc4 1.2.3-p4]) do |version|
      it "returns the major version token for #{version}" do
        expect(described_class.new(version).major).to eq Version::Token.create("1")
      end
    end
  end

  describe "#minor" do
    test_each([
      ["1", nil],
      ["1.2", "2"],
      ["1.2.3", "2"],
      ["1.2.3alpha", "2"],
      ["1.2.3alpha4", "2"],
      ["1.2.3beta4", "2"],
      ["1.2.3pre4", "2"],
      ["1.2.3rc4", "2"],
      ["1.2.3-p4", "2"],
    ]) do |version, expected|
      it "returns minor version token for #{version.inspect}" do
        expect(described_class.new(version).minor).to eq(expected && Version::Token.create(expected))
      end
    end
  end

  describe "#patch" do
    test_each([
      ["1", nil],
      ["1.2", nil],
      ["1.2.3", "3"],
      ["1.2.3alpha", "3"],
      ["1.2.3alpha4", "3"],
      ["1.2.3beta4", "3"],
      ["1.2.3pre4", "3"],
      ["1.2.3rc4", "3"],
      ["1.2.3-p4", "3"],
      ["R16B02", "B02"],
    ]) do |version, expected|
      it "returns patch version token for #{version.inspect}" do
        expect(described_class.new(version).patch).to eq(expected && Version::Token.create(expected))
      end
    end
  end

  describe "#major_minor" do
    test_each([
      ["1", "1"],
      ["1.2", "1.2"],
      ["1.2.3", "1.2"],
      ["1.2.3alpha", "1.2"],
      ["1.2.3alpha4", "1.2"],
      ["1.2.3beta4", "1.2"],
      ["1.2.3pre4", "1.2"],
      ["1.2.3rc4", "1.2"],
      ["1.2.3-p4", "1.2"],
    ]) do |version, expected|
      it "returns major.minor version for #{version.inspect}" do
        expect(described_class.new(version).major_minor).to eq(described_class.new(expected))
      end
    end

    it "returns Version::NULL for a version without letters or digits" do
      expect(described_class.new("-").major_minor).to be(Version::NULL)
    end
  end

  describe "#major_minor_patch" do
    test_each([
      ["1", "1"],
      ["1.2", "1.2"],
      ["1.2.3", "1.2.3"],
      ["1.2.3alpha", "1.2.3"],
      ["1.2.3alpha4", "1.2.3"],
      ["1.2.3beta4", "1.2.3"],
      ["1.2.3pre4", "1.2.3"],
      ["1.2.3rc4", "1.2.3"],
      ["1.2.3-p4", "1.2.3"],
    ]) do |version, expected|
      it "returns major.minor.patch version for #{version.inspect}" do
        expect(described_class.new(version).major_minor_patch).to eq(described_class.new(expected))
      end
    end

    it "returns Version::NULL for a version without letters or digits" do
      expect(described_class.new("-").major_minor_patch).to be(Version::NULL)
    end
  end

  describe "::parse" do
    it "returns a NULL version when the URL cannot be parsed" do
      expect([described_class.parse("https://brew.sh/blah.tar"), described_class.parse("foo")]).to all(be_null)
    end
  end

  describe "::detect" do
    matcher :be_detected_from do |url, tag: nil|
      match do |expected|
        @detected = Version.detect(url, tag:)
        @detected == expected
      end

      failure_message do |expected|
        message = <<~EOS
          expected: %s
          detected: %s
        EOS
        format(message, expected, @detected)
      end
    end

    specify "version all dots" do
      expect(described_class.new("1.14"))
        .to be_detected_from("https://brew.sh/foo.bar.la.1.14.zip")
    end

    specify "version underscore separator" do
      expect(described_class.new("1.1"))
        .to be_detected_from("https://brew.sh/grc_1.1.tar.gz")
    end

    specify "boost version style" do
      expect(described_class.new("1.39.0"))
        .to be_detected_from("https://brew.sh/boost_1_39_0.tar.bz2")
    end

    specify "erlang version style" do
      expect(described_class.new("R13B"))
        .to be_detected_from("https://erlang.org/download/otp_src_R13B.tar.gz")
    end

    specify "another erlang version style" do
      expect(described_class.new("R15B01"))
        .to be_detected_from("https://github.com/erlang/otp/tarball/OTP_R15B01")
    end

    specify "yet another erlang version style" do
      expect(described_class.new("R15B03-1"))
        .to be_detected_from("https://github.com/erlang/otp/tarball/OTP_R15B03-1")
    end

    specify "p7zip version style" do
      expect(described_class.new("9.04"))
        .to be_detected_from("https://kent.dl.sourceforge.net/sourceforge/p7zip/p7zip_9.04_src_all.tar.bz2")
    end

    specify "new github style" do
      expect(described_class.new("1.1.4"))
        .to be_detected_from("https://github.com/sam-github/libnet/tarball/libnet-1.1.4")
    end

    specify "codeload style" do
      expect(described_class.new("0.7.1"))
        .to be_detected_from("https://codeload.github.com/gsamokovarov/jump/tar.gz/v0.7.1")
    end

    specify "gloox beta style" do
      expect(described_class.new("1.0-beta7"))
        .to be_detected_from("https://camaya.net/download/gloox-1.0-beta7.tar.bz2")
    end

    specify "sphinx beta style" do
      expect(described_class.new("1.10-beta"))
        .to be_detected_from("http://sphinxsearch.com/downloads/sphinx-1.10-beta.tar.gz")
    end

    specify "astyle version style" do
      expect(described_class.new("1.23"))
        .to be_detected_from("https://kent.dl.sourceforge.net/sourceforge/astyle/astyle_1.23_macosx.tar.gz")
    end

    specify "version dos2unix" do
      expect(described_class.new("3.1"))
        .to be_detected_from("http://www.sfr-fresh.com/linux/misc/dos2unix-3.1.tar.gz")
    end

    test_each([
      # Version internal dash
      ["1.1-2", "https://brew.sh/foo-arse-1.1-2.tar.gz"],
      ["3.3.04-1", "https://brew.sh/3.3.04-1.tar.gz"],
      ["1.2-20200102", "https://brew.sh/v1.2-20200102.tar.gz"],
      ["3.6.6-0.2", "https://brew.sh/v3.6.6-0.2.tar.gz"],
      # Version sourceforge download
      ["1.21", "https://sourceforge.net/foo_bar-1.21.tar.gz/download"],
      ["1.21", "https://sf.net/foo_bar-1.21.tar.gz/download"],
      # Debian style dotless
      ["1", "https://deb.debian.org/debian/pool/main/e/example/example_1.orig.tar.gz"],
      ["20040914", "https://deb.debian.org/debian/pool/main/e/example/example_20040914.orig.tar.gz"],
      # Unstable version style
      ["1.3.0-beta.1", "https://registry.npmjs.org/@angular/cli/-/cli-1.3.0-beta.1.tgz"],
      ["2.074.0-beta1", "https://github.com/dlang/dmd/archive/v2.074.0-beta1.tar.gz"],
      ["2.074.0-rc1", "https://github.com/dlang/dmd/archive/v2.074.0-rc1.tar.gz"],
      ["5.0.0-alpha10", "https://github.com/premake/premake-core/releases/download/v5.0.0-alpha10/premake-5.0.0-alpha10-src.zip"],
      # Jenkins version style
      ["1.486", "https://mirrors.jenkins-ci.org/war/1.486/jenkins.war"],
      ["0.10.11", "https://github.com/hechoendrupal/DrupalConsole/releases/download/0.10.11/drupal.phar"],
      # Char prefixed, url-only version style
      ["1.9.293", "https://github.com/clojure/clojurescript/releases/download/r1.9.293/cljs.jar"],
      ["0.6.1", "https://github.com/fibjs/fibjs/releases/download/v0.6.1/fullsrc.zip"],
      ["1.9", "https://wwwlehre.dhbw-stuttgart.de/~sschulz/WORK/E_DOWNLOAD/V_1.9/E.tgz"],
      # W.x.y.z url-only version style
      ["2.3.2.0", "https://github.com/JustArchi/ArchiSteamFarm/releases/download/2.3.2.0/ASF.zip"],
      ["1.7.5.2", "https://people.gnome.org/~newren/eg/download/1.7.5.2/eg"],
      # Dash version style
      ["3.4", "https://www.antlr.org/download/antlr-3.4-complete.jar"],
      ["9.2", "https://cdn.nuxeo.com/nuxeo-9.2/nuxeo-server-9.2-tomcat.zip"],
      ["0.181", "https://search.maven.org/remotecontent?filepath=com/facebook/presto/presto-cli/0.181/presto-cli-0.181-executable.jar"],
      ["1.2.3", "https://search.maven.org/remotecontent?filepath=org/apache/orc/orc-tools/1.2.3/orc-tools-1.2.3-uber.jar"],
      # Ghc version style
      ["7.0.4", "https://www.haskell.org/ghc/dist/7.0.4/ghc-7.0.4-x86_64-apple-darwin.tar.bz2"],
      ["7.0.4", "https://www.haskell.org/ghc/dist/7.0.4/ghc-7.0.4-i386-apple-darwin.tar.bz2"],
      # Win version style
      ["0.9.17", "https://ftpmirror.gnu.org/libmicrohttpd/libmicrohttpd-0.9.17-w32.zip"],
      ["1.29", "https://ftpmirror.gnu.org/libidn/libidn-1.29-win64.zip"],
      # With arch
      ["4.0.18-1", "https://ftpmirror.gnu.org/mtools/mtools-4.0.18-1.i686.rpm"],
      ["5.5.7-5", "https://ftpmirror.gnu.org/autogen/autogen-5.5.7-5.i386.rpm"],
      ["2.8", "https://ftpmirror.gnu.org/libtasn1/libtasn1-2.8-x86.zip"],
      ["2.8", "https://ftpmirror.gnu.org/libtasn1/libtasn1-2.8-x64.zip"],
      ["4.0.18", "https://ftpmirror.gnu.org/mtools/mtools_4.0.18_i386.deb"],
      # Opam version
      ["2.18.3", "https://opam.ocaml.org/archives/lablgtk.2.18.3+opam.tar.gz"],
      ["1.9", "https://opam.ocaml.org/archives/sha.1.9+opam.tar.gz"],
      ["0.99.2", "https://opam.ocaml.org/archives/ppx_tools.0.99.2+opam.tar.gz"],
      ["1.0.2", "https://opam.ocaml.org/archives/easy-format.1.0.2+opam.tar.gz"],
      # No extension version
      ["1.8.12", "https://waf.io/waf-1.8.12"],
      ["0.7.1", "https://codeload.github.com/gsamokovarov/jump/tar.gz/v0.7.1"],
      ["0.9.1234", "https://my.datomic.com/downloads/free/0.9.1234"],
      ["1.2.3", "https://my.datomic.com/downloads/free/1.2.3"],
    ]) do |version, url|
      it "detects #{version} in #{url}" do
        expect(described_class.new(version)).to be_detected_from(url)
      end
    end

    specify "version single digit" do
      expect(described_class.new("45"))
        .to be_detected_from("https://brew.sh/foo_bar.45.tar.gz")
    end

    specify "noseparator single digit" do
      expect(described_class.new("45"))
        .to be_detected_from("https://brew.sh/foo_bar45.tar.gz")
    end

    specify "version developer that hates us format" do
      expect(described_class.new("1.2.3"))
        .to be_detected_from("https://brew.sh/foo-bar-la.1.2.3.tar.gz")
    end

    specify "version regular" do
      expect(described_class.new("1.21"))
        .to be_detected_from("https://brew.sh/foo_bar-1.21.tar.gz")
    end

    specify "version github" do
      expect(described_class.new("1.0.5"))
        .to be_detected_from("https://github.com/lloyd/yajl/tarball/1.0.5")
    end

    specify "version github with high patch number" do
      expect(described_class.new("1.2.34"))
        .to be_detected_from("https://github.com/lloyd/yajl/tarball/v1.2.34")
    end

    specify "yet another version" do
      expect(described_class.new("0.15.1b"))
        .to be_detected_from("https://brew.sh/mad-0.15.1b.tar.gz")
    end

    specify "lame version style" do
      expect(described_class.new("398-2"))
        .to be_detected_from("https://kent.dl.sourceforge.net/sourceforge/lame/lame-398-2.tar.gz")
    end

    specify "ruby version style" do
      expect(described_class.new("1.9.1-p243"))
        .to be_detected_from("ftp://ftp.ruby-lang.org/pub/ruby/1.9/ruby-1.9.1-p243.tar.gz")
    end

    specify "omega version style" do
      expect(described_class.new("0.80.2"))
        .to be_detected_from("http://www.alcyone.com/binaries/omega/omega-0.80.2-src.tar.gz")
    end

    specify "rc style" do
      expect(described_class.new("1.2.2rc1"))
        .to be_detected_from("https://downloads.xiph.org/releases/vorbis/libvorbis-1.2.2rc1.tar.bz2")
    end

    specify "dash rc style" do
      expect(described_class.new("1.8.0-rc1"))
        .to be_detected_from("https://ftp.mozilla.org/pub/mozilla.org/js/js-1.8.0-rc1.tar.gz")
    end

    specify "angband version style" do
      expect(described_class.new("3.0.9b"))
        .to be_detected_from("http://rephial.org/downloads/3.0/angband-3.0.9b-src.tar.gz")
    end

    specify "stable suffix" do
      expect(described_class.new("1.4.14b"))
        .to be_detected_from("https://www.monkey.org/~provos/libevent-1.4.14b-stable.tar.gz")
    end

    specify "debian style" do
      expect(described_class.new("3.03"))
        .to be_detected_from("https://ftp.de.debian.org/debian/pool/main/s/sl/sl_3.03.orig.tar.gz")
    end

    specify "debian style with letter suffix" do
      expect(described_class.new("1.01b"))
        .to be_detected_from("https://ftp.de.debian.org/debian/pool/main/m/mmv/mmv_1.01b.orig.tar.gz")
    end

    specify "bottle style" do
      expect(described_class.new("4.8.0"))
        .to be_detected_from("https://homebrew.bintray.com/bottles/qt-4.8.0.big_sur.bottle.tar.gz")
    end

    specify "versioned bottle style" do
      expect(described_class.new("4.8.1"))
        .to be_detected_from("https://homebrew.bintray.com/bottles/qt-4.8.1.big_sur.bottle.1.tar.gz")
    end

    specify "erlang bottle style" do
      expect(described_class.new("R15B"))
        .to be_detected_from("https://homebrew.bintray.com/bottles/erlang-R15B.big_sur.bottle.tar.gz")
    end

    specify "another erlang bottle style" do
      expect(described_class.new("R15B01"))
        .to be_detected_from("https://homebrew.bintray.com/bottles/erlang-R15B01.monterey.bottle.tar.gz")
    end

    specify "yet another erlang bottle style" do
      expect(described_class.new("R15B03-1"))
        .to be_detected_from("https://homebrew.bintray.com/bottles/erlang-R15B03-1.monterey.bottle.tar.gz")
    end

    specify "imagemagick style" do
      expect(described_class.new("6.7.5-7"))
        .to be_detected_from("https://downloads.sf.net/project/machomebrew/mirror/ImageMagick-6.7.5-7.tar.bz2")
    end

    specify "imagemagick bottle style" do
      expect(described_class.new("6.7.5-7"))
        .to be_detected_from("https://homebrew.bintray.com/bottles/imagemagick-6.7.5-7.big_sur.bottle.tar.gz")
    end

    specify "imagemagick versioned bottle style" do
      expect(described_class.new("6.7.5-7"))
        .to be_detected_from("https://homebrew.bintray.com/bottles/imagemagick-6.7.5-7.lion.bottle.1.tar.gz")
    end

    specify "date-based version style" do
      expect(described_class.new("2017-04-17"))
        .to be_detected_from("https://brew.sh/dada-v2017-04-17.tar.gz")
    end

    specify "GitHub release tag takes precedence over asset filename" do
      url = "https://github.com/dvorka-oss/hstr/releases/download/v3.2/hstr-3.2.0-tarball.tgz"

      expect(described_class.detect(url).to_s).to eq("3.2")
    end

    specify "apache version style" do
      expect(described_class.new("1.2.0-rc2"))
        .to be_detected_from(
          "https://www.apache.org/dyn/closer.cgi?path=/cassandra/1.2.0/apache-cassandra-1.2.0-rc2-bin.tar.gz",
        )
    end

    specify "jpeg version style" do
      expect(described_class.new("8d"))
        .to be_detected_from("https://www.ijg.org/files/jpegsrc.v8d.tar.gz")
    end

    specify "pypy version style" do
      expect(described_class.new("1.4.1"))
        .to be_detected_from("https://pypy.org/download/pypy-1.4.1-osx.tar.bz2")
    end

    specify "openssl version style" do
      expect(described_class.new("0.9.8s"))
        .to be_detected_from("https://www.openssl.org/source/openssl-0.9.8s.tar.gz")
    end

    specify "xaw3d version style" do
      expect(described_class.new("1.5E"))
        .to be_detected_from("ftp://ftp.visi.com/users/hawkeyd/X/Xaw3d-1.5E.tar.gz")
    end

    specify "assimp version style" do
      expect(described_class.new("2.0.863"))
        .to be_detected_from("https://downloads.sourceforge.net/project/assimp/assimp-2.0/assimp--2.0.863-sdk.zip")
    end

    specify "cmucl version style" do
      expect(described_class.new("20c"))
        .to be_detected_from(
          "https://common-lisp.net/project/cmucl/downloads/release/20c/cmucl-20c-x86-darwin.tar.bz2",
        )
    end

    specify "fann version style" do
      expect(described_class.new("2.1.0beta"))
        .to be_detected_from("https://downloads.sourceforge.net/project/fann/fann/2.1.0beta/fann-2.1.0beta.zip")
    end

    specify "grads version style" do
      expect(described_class.new("2.0.1"))
        .to be_detected_from("ftp://iges.org/grads/2.0/grads-2.0.1-bin-darwin9.8-intel.tar.gz")
    end

    specify "haxe version style" do
      expect(described_class.new("2.08"))
        .to be_detected_from("https://haxe.org/file/haxe-2.08-osx.tar.gz")
    end

    specify "imap version style" do
      expect(described_class.new("2007f"))
        .to be_detected_from("ftp://ftp.cac.washington.edu/imap/imap-2007f.tar.gz")
    end

    specify "suite3270 version style" do
      expect(described_class.new("3.3.12ga7"))
        .to be_detected_from(
          "https://downloads.sourceforge.net/project/x3270/x3270/3.3.12ga7/suite3270-3.3.12ga7-src.tgz",
        )
    end

    specify "wwwoffle version style" do
      expect(described_class.new("2.9h"))
        .to be_detected_from("http://www.gedanken.demon.co.uk/download-wwwoffle/wwwoffle-2.9h.tgz")
    end

    specify "synergy version style" do
      expect(described_class.new("1.3.6p2"))
        .to be_detected_from("http://synergy.googlecode.com/files/synergy-1.3.6p2-MacOSX-Universal.zip")
    end

    specify "fontforge version style" do
      expect(described_class.new("20120731"))
        .to be_detected_from(
          "https://downloads.sourceforge.net/project/fontforge/fontforge-source/fontforge_full-20120731-b.tar.bz2",
        )
    end

    specify "ezlupdate version style" do
      expect(described_class.new("2011.10"))
        .to be_detected_from(
          "https://github.com/downloads/ezsystems" \
          "/ezpublish-legacy/ezpublish_community_project-2011.10-with_ezc.tar.bz2",
        )
    end

    specify "aespipe version style" do
      expect(described_class.new("2.4c"))
        .to be_detected_from("http://loop-aes.sourceforge.net/aespipe/aespipe-v2.4c.tar.bz2")
    end

    specify "breseq version style" do
      expect(described_class.new("0.35.1"))
        .to be_detected_from(
          "https://github.com/barricklab/breseq" \
          "/releases/download/v0.35.1/breseq-0.35.1.Source.tar.gz",
        )
    end

    specify "wildfly version style" do
      expect(described_class.new("20.0.1"))
        .to be_detected_from("https://download.jboss.org/wildfly/20.0.1.Final/wildfly-20.0.1.Final.tar.gz")
    end

    specify "trinity version style" do
      expect(described_class.new("2.10.0"))
        .to be_detected_from(
          "https://github.com/trinityrnaseq/trinityrnaseq" \
          "/releases/download/v2.10.0/trinityrnaseq-v2.10.0.FULL.tar.gz",
        )
    end

    specify "dash separated version" do
      expect(described_class.new("6-20151227"))
        .to be_detected_from("ftp://gcc.gnu.org/pub/gcc/snapshots/6-20151227/gcc-6-20151227.tar.bz2")
    end

    specify "semver in middle of URL" do
      expect(described_class.new("7.1.10"))
        .to be_detected_from("https://php.net/get/php-7.1.10.tar.gz/from/this/mirror")
    end

    specify "from tag" do
      expect(described_class.new("1.2.3"))
        .to be_detected_from("https://github.com/foo/bar.git", tag: "v1.2.3-stable")
    end

    specify "beta from tag" do
      expect(described_class.new("1.2.3-beta1"))
        .to be_detected_from("https://github.com/foo/bar.git", tag: "v1.2.3-beta1")
    end
  end

  describe Pathname do
    specify "#version" do
      d = HOMEBREW_CELLAR/"foo-0.1.9"
      d.mkpath
      expect(d.version).to eq(Version.new("0.1.9"))
    end
  end
end
