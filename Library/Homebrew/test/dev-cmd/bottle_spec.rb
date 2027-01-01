# typed: true
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/bottle"
require "rubygems/package"
require "zlib"

RSpec.describe Homebrew::DevCmd::Bottle do
  def stub_hash(parameters)
    root_url = parameters[:root_url] || HOMEBREW_BOTTLE_DEFAULT_DOMAIN
    sbom_field = parameters[:sbom] ? ",\"sbom\":#{parameters[:sbom].to_json}" : ""
    tab_field = parameters[:tab] ? ",\"tab\":#{parameters[:tab].to_json}" : ""
    <<~JSON
      {
        "#{parameters[:name]}":{
           "formula":{
              "pkg_version":"#{parameters[:version]}",
              "path":"#{parameters[:path]}"
           },
           "bottle":{
              "root_url":"#{root_url}",
              "prefix":"/usr/local",
              "cellar":"#{parameters[:cellar]}",
              "rebuild":0,
              "tags":{
                 "#{parameters[:os]}":{
                    "filename":"#{parameters[:filename]}",
                    "local_filename":"#{parameters[:local_filename]}",
                    "sha256":"#{parameters[:sha256]}"
                    #{sbom_field}
                    #{tab_field}
                 }
              }
           }
        }
      }
    JSON
  end

  it_behaves_like "parseable arguments"

  describe "#binary_relocation_diagnostic_string" do
    let(:bottle) { described_class.new(["--no-rebuild", "testball"]) }
    let(:relative_path) { Pathname("bin/dbus-daemon") }

    it "returns the match unchanged when it is valid UTF-8" do
      # Matches are always tagged `ASCII-8BIT`, as `Utils.popen_read` reads in binary mode.
      match = "/opt/homebrew/Cellar".b

      result = bottle.binary_relocation_diagnostic_string(match, relative_path, "1000")

      expect(result).to eq("/opt/homebrew/Cellar").and have_attributes(encoding: Encoding::UTF_8)
    end

    it "warns when scrubbing a match that is not valid UTF-8" do
      # Mimics `strings -` gluing invalid UTF-8 bytes onto an adjacent real string.
      match = "\xFF\xFF\xFF\xFF/opt/homebrew/Cellar".b

      expect(bottle).to receive(:opoo)
        .with("Scrubbing string with invalid encoding in #{relative_path} at offset 0x203cc")

      bottle.binary_relocation_diagnostic_string(match, relative_path, "203cc")
    end

    it "scrubs a match that is not valid UTF-8, keeping the rest of the string" do
      # Mimics `strings -` gluing invalid UTF-8 bytes onto an adjacent real string.
      match = "\xFF\xFF\xFF\xFF/opt/homebrew/Cellar".b
      allow(bottle).to receive(:opoo)

      result = bottle.binary_relocation_diagnostic_string(match, relative_path, "203cc")

      expect(result).to have_attributes(encoding: Encoding::UTF_8, valid_encoding?: true)
        .and end_with("/opt/homebrew/Cellar")
    end
  end

  context "with a bottle whose paths cannot be replaced" do
    let(:test_formula) { formula("testball", url: "https://brew.sh/testball-1.0.tar.gz") }

    let(:tap) do
      instance_double(
        Tap,
        installed?: true,
        path:       HOMEBREW_REPOSITORY,
        git_head:   "HEAD",
        remote:     "https://github.com/Homebrew/homebrew-core",
      )
    end

    let(:keg) { instance_double(Keg) }

    let(:bottle) { described_class.new(["--no-rebuild", test_formula.name]) }

    before do
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
      allow(bottle.args.named).to receive(:to_resolved_formulae).with(uniq: false).and_return([test_formula])
      allow(test_formula).to receive_messages(latest_version_installed?: true, tap:, runtime_dependencies: [])
      allow(Utils::Bottles).to receive(:built_as?).with(test_formula).and_return(true)

      allow(Keg).to receive(:new).with(test_formula.prefix).and_return(keg)
      allow(keg).to receive(:delete_pyc_files!).and_raise("placeholdering failed")
      allow(keg).to receive(:replace_placeholders_with_locations).and_raise("restoration ran")
    end

    it "does not restore locations when placeholdering fails" do
      expect do
        bottle.bottle_keg(test_formula, keg, tap, Pathname.pwd/"testball.tar.gz", Pathname.pwd/"testball.tar",
                          padded: false, runtime_names: [test_formula.name])
      end.to raise_error(RuntimeError, "placeholdering failed")
    end
  end

  it "records relocatability in the archived receipt" do
    test_formula = formula("testball", url: "https://brew.sh/testball-1.0.tar.gz")
    test_formula.prefix.mkpath
    bottle = described_class.new(["--no-rebuild", test_formula.name])
    allow(SBOM).to receive(:create).and_return(instance_double(SBOM, write: nil))
    allow(bottle).to receive(:archive_keg) do
      expect(JSON.parse((test_formula.prefix/AbstractTab::FILENAME).read)).to include("bottle_relocatable" => true)
    end

    bottle.bottle_keg(test_formula, Keg.new(test_formula.prefix), CoreTap.instance,
                      Pathname("testball.tar.gz"), Pathname("testball.tar"),
                      padded: false, runtime_names: [test_formula.name])
  end

  describe "building a bottle", :integration_test do
    let(:formula) { Formula["testball"] }

    let(:diagnostics) { bottle_tag.fetch("binary_relocation_diagnostics") }

    before do
      setup_test_formula "testball",
                         tab_attributes: { built_as_bottle: true, built_prefix: Keg::PREFIX_PLACEHOLDER }

      # `brew bottle` should not fail with dead symlink
      # https://github.com/Homebrew/legacy-homebrew/issues/49007
      formula.prefix.cd do
        FileUtils.ln_s "not-exist", "symlink"
      end
      formula.libexec.mkpath
      prefix_data = Array.new(Homebrew::DevCmd::Bottle::MAXIMUM_STRING_MATCHES + 1, formula.libexec.to_s).join("\0")
      (formula.libexec/"raw-prefix").binwrite(
        "\0#{prefix_data}\0",
      )
      require "patchelf"
      library = formula.libexec/"José/libhello.so.0"
      library.dirname.mkpath
      FileUtils.cp TEST_FIXTURE_DIR/"elf/libhello.so.0", library
      FileUtils.cp TEST_FIXTURE_DIR/"elf/hello", formula.libexec/"elf-prefix"
      patcher = PatchELF::Patcher.new((formula.libexec/"elf-prefix").to_s, on_error: :silent)
      patcher.add_needed(library.to_s.b)
      patcher.save
    end

    def bottle_tag
      JSON.parse(Pathname(Dir["testball--0.1*.bottle.json"].fetch(0)).read)
          .dig("testball", "bottle", "tags")
          .values
          .fetch(0)
    end

    def expect_bottle(*args)
      stderr = if !Sandbox.available?
        "Warning: Sandbox unavailable: processing downloaded files without sandboxing.\n"
      elsif Sandbox.nested_sandbox?
        "Warning: Processing downloaded files without Homebrew's sandbox; relying on the outer sandbox.\n"
      elsif OS.linux? && (abi = Sandbox::Landlock.abi_version) && abi < 10
        network_warning = if abi >= 4
          "Applying the network restrictions supported by this kernel."
        else
          "This kernel cannot restrict network access."
        end
        "Warning: Landlock ABI 10 or later is required to deny all network access; found ABI #{abi}. " \
          "#{network_warning}\n"
      else
        ""
      end

      stderr = "" if args.include?("--skip-relocation") || Sandbox.inherited_sandbox?

      expect { brew "bottle", "--no-rebuild", "--json", *args, "testball" }
        .to output(/testball--0\.1.*\.bottle\.tar\.gz/).to_stdout
        .and output(stderr).to_stderr
        .and be_a_success
    end

    after do
      FileUtils.rm_f Dir.glob("testball--0.1*.bottle.tar.gz")
      FileUtils.rm_f Dir.glob("testball--0.1*.bottle.json")
    end

    it "records the changed and relocated files", :aggregate_failures, :uses_sandbox do
      expect_bottle
      expect(HOMEBREW_CELLAR/"testball-bottle.tar").not_to exist
      expect(bottle_tag.fetch("tab")).to include({
        "changed_files"           => be_an(Array),
        "linkage_files"           => be_an(Array),
        "binary_relocation_files" => include("libexec/raw-prefix", "libexec/elf-prefix"),
        "built_prefix"            => HOMEBREW_PREFIX.to_s,
      })
    end

    it "limits binary relocation diagnostics", :aggregate_failures, :uses_sandbox do
      expect_bottle
      expect(diagnostics.size).to eq(Homebrew::DevCmd::Bottle::MAXIMUM_STRING_MATCHES)
      expect(diagnostics).to include(
        include("path" => "libexec/raw-prefix", "string" => formula.libexec.to_s, "offset" => be_an(Integer)),
      )
    end

    it "omits the relocation metadata with --skip-relocation", :aggregate_failures do
      expect_bottle("--skip-relocation")
      keys = %w[changed_files linkage_files binary_relocation_files]
      expect(bottle_tag.fetch("tab").values_at(*keys)).to eq([nil, nil, nil])
    end
  end

  context "with metadata selecting a source outside the named formula's tap" do
    let(:path) { mktmpdir/"testball.rb" }

    before do
      write_test_file(CoreTap.instance.new_formula_path("testball"), <<~RUBY)
        class Testball < Formula
          url "https://example.com/testball-0.1.tar.gz"
        end
      RUBY

      path.write 'raise "Untrusted formula evaluated"'
    end

    it "rejects the source" do
      json = path.dirname/"testball.bottle.json"
      json.write stub_hash(name: "testball", version: "1.0", path: path.relative_path_from(HOMEBREW_REPOSITORY),
                           cellar: "any_skip_relocation", os: "arm64_tahoe", sha256: "a" * 64)
      expect { described_class.new(["--merge", "--write", "--no-commit", json.to_s]).run }
        .to raise_error(UsageError, /installed tap formula/)
    end
  end

  it "replaces a conditional Ruby checksum without inspecting it unless keeping old bottles" do
    source = write_test_file(CoreTap.instance.new_formula_path("testball"), <<~RUBY)
      class Testball < Formula
        url "https://example.org/testball-1.0.tar.gz"
        bottle do
          sha256 arm64_sonoma: "#{"a" * 64}" if OS.mac?
        end
      end
    RUBY
    metadata = mktmpdir/"testball--1.0.arm64_tahoe.bottle.json"
    metadata.write stub_hash(name: "testball", version: "1.0", path: source, cellar: "any",
                             os: "arm64_tahoe", sha256: "b" * 64)
    described_class.new(["--merge", "--write", "--no-commit", metadata.to_s]).run
    expect(source.read).not_to include("if OS.mac?")
  end

  context "when merging a bottle into a JSONC formula" do
    let(:source) { CoreTap.instance.new_formula_path("jsonbrew").sub_ext(".jsonc") }
    let(:metadata) { mktmpdir/"jsonbrew--1.0.arm64_tahoe.bottle.json" }

    before do
      write_test_file(source, JSON.generate(version: "1.0", url: "https://brew.sh/jsonbrew-1.0.tar.gz",
                                            sha256: "a" * 64, install: ["configure", "make install"]))
      metadata.write stub_hash(name: "jsonbrew", version: "1.0", path: source, cellar: "any",
                               os: "arm64_tahoe", sha256: "b" * 64)
    end

    it "preserves JSONC comments outside the updated bottle", :aggregate_failures do
      source.write("// top\n#{source.read.delete_suffix("}")}, /* keep */ }")
      described_class.new(["--merge", "--write", "--no-commit", metadata.to_s]).run
      expect(source.read).to include("// top", "/* keep */")
      Formulary.clear_cache
      expect(Formulary.from_path(source).bottle_specification.checksums.first&.fetch("digest").to_s).to eq("b" * 64)
    end

    it "prints JSON when previewing the merge" do
      expect { described_class.new(["--merge", metadata.to_s]).run }.to output(/"bottle":/).to_stdout_from_any_process
    end

    it "rejects custom download strategies" do
      expect { described_class.new(["--merge", "--root-url-using=curl", metadata.to_s]).run }
        .to raise_error(UsageError, /--root-url-using/)
    end

    it "adds a reloadable bottle without losing the recipe", :aggregate_failures do
      original = JSON.parse(source.read)
      described_class.new(["--merge", "--write", "--no-commit", metadata.to_s]).run
      expect(JSON.parse(source.read).except("bottle")).to eq(original)
      expect(JSON.parse(source.read).fetch("bottle")).not_to have_key("root_url")
      Formulary.clear_cache
      expect(Formulary.from_path(source).bottle_specification.checksums.fetch(0).fetch("digest").to_s).to eq("b" * 64)
    end

    it "keeps existing platform checksums on request" do
      files = { "arm64_sonoma" => { "cellar" => "any", "sha256" => "c" * 64 } }
      source.write JSON.generate(JSON.parse(source.read).merge("bottle" => { "files" => files }))
      described_class.new(["--merge", "--write", "--keep-old", "--no-commit", metadata.to_s]).run
      expect(JSON.parse(source.read).dig("bottle", "files")).to eq(
        files.merge("arm64_tahoe" => { "cellar" => "any", "sha256" => "b" * 64 }),
      )
    end
  end

  context "when merging identical bottles" do
    let(:cellar) { "any" }
    let(:directory) { mktmpdir }
    let(:all_bottle) { directory/"testball--1.0.all.bottle.tar.gz" }
    let(:target) { directory/"marker" }

    before do
      path = CoreTap.instance.new_formula_path("testball")
      write_test_file(path, <<~RUBY)
        class Testball < Formula
          url "https://example.com/testball-1.0.tar.gz"
        end
      RUBY
      %w[arm64_tahoe arm64_sequoia].each do |tag|
        (directory/"testball--1.0.#{tag}.bottle.json").write stub_hash(
          name: "testball", version: "1.0", path:, cellar:, os: tag, sha256: "a" * 64,
        )
        (directory/"testball--1.0.#{tag}.bottle.tar.gz").write("bottle")
      end
      target.write("original")
    end

    def merge_bottles
      directory.cd { described_class.new(["--merge", "--write", "--no-commit", *Dir["*.bottle.json"]]).run }
    end

    context "when verified at shorter prefixes" do
      let(:cellar) { "any_shorter" }

      it "preserves the marker on each platform instead of creating an all bottle" do
        merge_bottles

        expect(CoreTap.instance.new_formula_path("testball").read.scan(/cellar: :any_shorter, (\w+):/).flatten)
          .to contain_exactly("arm64_tahoe", "arm64_sequoia")
      end
    end

    it "replaces an all bottle symlink without changing its target" do
      all_bottle.make_symlink(target)
      merge_bottles

      expect([all_bottle.symlink?, all_bottle.read, target.read]).to eq([false, "bottle", "original"])
    end

    it "replaces an all bottle hard link without changing the other file" do
      File.link(target, all_bottle)
      merge_bottles

      expect([all_bottle.read, target.read]).to eq(["bottle", "original"])
    end

    it "prints the platform checksum of a single bottle by default" do
      expect { described_class.new(["--merge", (directory/"testball--1.0.arm64_tahoe.bottle.json").to_s]).run }
        .to output(/arm64_tahoe:.*#{"a" * 64}/).to_stdout_from_any_process
    end
  end

  context "when merging a rebuilt bottle into a formula with a bottle block" do
    let(:directory) { mktmpdir }
    # Not `testball`: once another spec has loaded the `Testball` fixture class, the merge mistakes it for
    # the formula at `origin/HEAD`.
    let(:formula_path) { CoreTap.instance.new_formula_path("rebottled") }
    let(:bottle_json) { directory/"rebottled--1.0.arm64_tahoe.bottle.json" }
    let(:bottle_file) { directory/"rebottled--1.0.arm64_tahoe.bottle.tar.gz" }

    before do
      write_test_file(formula_path, <<~RUBY)
        class Rebottled < Formula
          url "https://example.com/rebottled-1.0.tar.gz"

          bottle do
            rebuild 1
            sha256 cellar: :any, arm64_tahoe: "#{"a" * 64}"
          end
        end
      RUBY
      bottle_file.write("bottle")
    end

    def merge_bottle(*flags, sha256:)
      bottle_json.write stub_hash(name: "rebottled", version: "1.0", path: formula_path, cellar: "any",
                                  os: "arm64_tahoe", sha256:)
      directory.cd { described_class.new(["--merge", "--write", "--no-commit", *flags, bottle_json.to_s]).run }
    end

    it "does not change the formula for a bottle identical to the existing one" do
      expect { merge_bottle(sha256: "a" * 64) }.not_to(change(formula_path, :read))
    end

    it "removes a bottle identical to the existing one" do
      merge_bottle(sha256: "a" * 64)

      expect([bottle_json, bottle_file].select(&:exist?)).to be_empty
    end

    it "replaces the bottle block for a bottle with another checksum" do
      merge_bottle(sha256: "b" * 64)

      expect(formula_path.read).to include(%Q(sha256 cellar: :any, arm64_tahoe: "#{"b" * 64}"))
    end

    it "refuses to replace a checksum with `--keep-old`" do
      expect { merge_bottle("--keep-old", sha256: "b" * 64) }
        .to raise_error(SystemExit)
        .and output(/^sha256 arm64_tahoe: old: "a{64}", new: "b{64}"$/).to_stderr
    end
  end

  describe "--merge", :integration_test do
    let(:core_tap) { CoreTap.instance }
    let(:tarball) do
      if OS.linux?
        TEST_FIXTURE_DIR/"tarballs/testball-0.1-linux.tbz"
      else
        TEST_FIXTURE_DIR/"tarballs/testball-0.1.tbz"
      end
    end

    let(:bottle_sha256) { "8f9aecd233463da6a4ea55f5f88fc5841718c013f3e2a7941350d6130f1dc149" }

    def write_bottle_fixture(tag, sha256: bottle_sha256, cellar: "any_skip_relocation", **metadata)
      Pathname("#{TEST_TMPDIR}/testball-1.0.#{tag}.bottle.json").tap do |path|
        path.write stub_hash(
          name:           "testball",
          version:        "1.0",
          path:           "#{core_tap.path}/Formula/testball.rb",
          cellar:,
          os:             tag,
          filename:       "testball-1.0.#{tag}.bottle.tar.gz",
          local_filename: "testball--1.0.#{tag}.bottle.tar.gz",
          sha256:,
          **metadata,
        )
      end
    end

    before do
      write_bottle_fixture("arm64_big_sur")
      write_bottle_fixture(
        "big_sur",
        filename:       "hello-1.0.big_sur.bottle.tar.gz",
        local_filename: "hello--1.0.big_sur.bottle.tar.gz",
        sha256:         "a0af7dcbb5c83f6f3f7ecd507c2d352c1a018f894d51ad241ce8492fa598010f",
      )
      write_bottle_fixture("monterey", sha256: "5334dd344986e46b2aa4f0471cac7b0914bd7de7cb890a34415771788d03f2ac")
    end

    after do
      FileUtils.rm_f "#{TEST_TMPDIR}/testball-1.0.arm64_big_sur.bottle.json"
      FileUtils.rm_f "#{TEST_TMPDIR}/testball-1.0.monterey.bottle.json"
      FileUtils.rm_f "#{TEST_TMPDIR}/testball-1.0.big_sur.bottle.json"
      FileUtils.rm_f "#{TEST_TMPDIR}/testball-1.0.arm64_monterey.bottle.json"
    end

    def commit_testball(bottle_block: nil)
      core_tap.path.cd do
        system "git", "-c", "init.defaultBranch=master", "init"
        setup_test_formula("testball", bottle_block:)
        system "git", "add", "--all"
        system "git", "commit", "-m", "testball 0.1"
      end
    end

    def merge_bottles(*flags, tags: %w[arm64_big_sur big_sur monterey], env: {})
      paths = tags.map { |tag| "#{TEST_TMPDIR}/testball-1.0.#{tag}.bottle.json" }
      brew "bottle", "--merge", "--write", *flags, *paths, env
    end

    context "with no prior bottle block" do
      before { commit_testball }

      let(:expected_output) do
        Regexp.new(<<~'EOS')
          ==> testball
            bottle do
              sha256 cellar: :any_skip_relocation, arm64_big_sur: "8f9aecd233463da6a4ea55f5f88fc5841718c013f3e2a7941350d6130f1dc149"
              sha256 cellar: :any_skip_relocation, monterey:      "5334dd344986e46b2aa4f0471cac7b0914bd7de7cb890a34415771788d03f2ac"
              sha256 cellar: :any_skip_relocation, big_sur:       "a0af7dcbb5c83f6f3f7ecd507c2d352c1a018f894d51ad241ce8492fa598010f"
            end
          \[master [0-9a-f]{4,40}\] testball: add 1\.0 bottle\.
           1 file changed, 6 insertions\(\+\)
        EOS
      end

      it "adds the bottle block to a formula that has none", :aggregate_failures do
        expect { merge_bottles }.to output(expected_output).to_stdout
                                                           .and not_to_output.to_stderr.and be_a_success
        expect((core_tap.path/"Formula/testball.rb").read).to eq <<~RUBY
          class Testball < Formula
            desc "Some test"
            homepage "https://brew.sh/testball"
            url "file://#{tarball}"
            sha256 "#{tarball.sha256}"

            bottle do
              sha256 cellar: :any_skip_relocation, arm64_big_sur: "8f9aecd233463da6a4ea55f5f88fc5841718c013f3e2a7941350d6130f1dc149"
              sha256 cellar: :any_skip_relocation, monterey:      "5334dd344986e46b2aa4f0471cac7b0914bd7de7cb890a34415771788d03f2ac"
              sha256 cellar: :any_skip_relocation, big_sur:       "a0af7dcbb5c83f6f3f7ecd507c2d352c1a018f894d51ad241ce8492fa598010f"
            end

            option "with-foo", "Build with foo"

            def install
              (prefix/"foo"/"test").write("test") if build.with? "foo"
              prefix.install Dir["*"]
              (buildpath/"test.c").write \
              "#include <stdio.h>\\nint main(){printf(\\"test\\");return 0;}"
              bin.mkpath
              system ENV.cc, "test.c", "-o", bin/"test"
            end



            # something here

          end
        RUBY
      end
    end

    context "with an existing bottle block" do
      before do
        commit_testball(bottle_block: <<~RUBY)

          bottle do
            sha256 cellar: :any_skip_relocation, arm64_big_sur: "c3c650d75f5188f5d6edd351dd3215e141b73b8ec1cf9144f30e39cbc45de72e"
            sha256 cellar: :any_skip_relocation, big_sur:       "6b276491297d4052538bd2fd22d5129389f27d90a98f831987236a5b90511b98"
            sha256 cellar: :any_skip_relocation, monterey:      "16cf230afdfcb6306c208d169549cf8773c831c8653d2c852315a048960d7e72"
          end
        RUBY
      end

      let(:expected_output) do
        Regexp.new(<<~'EOS')
          ==> testball
            bottle do
              sha256 cellar: :any_skip_relocation, arm64_big_sur: "8f9aecd233463da6a4ea55f5f88fc5841718c013f3e2a7941350d6130f1dc149"
              sha256 cellar: :any_skip_relocation, monterey:      "5334dd344986e46b2aa4f0471cac7b0914bd7de7cb890a34415771788d03f2ac"
              sha256 cellar: :any_skip_relocation, big_sur:       "a0af7dcbb5c83f6f3f7ecd507c2d352c1a018f894d51ad241ce8492fa598010f"
            end
          \[master [0-9a-f]{4,40}\] testball: update 1\.0 bottle\.
           1 file changed, 3 insertions\(\+\), 3 deletions\(\-\)
        EOS
      end

      it "replaces the bottle block in a formula that already has a bottle block", :aggregate_failures do
        expect { merge_bottles }.to output(expected_output).to_stdout
                                                           .and not_to_output.to_stderr.and be_a_success
        expect((core_tap.path/"Formula/testball.rb").read).to eq <<~RUBY
          class Testball < Formula
            desc "Some test"
            homepage "https://brew.sh/testball"
            url "file://#{tarball}"
            sha256 "#{tarball.sha256}"

            option "with-foo", "Build with foo"

            bottle do
              sha256 cellar: :any_skip_relocation, arm64_big_sur: "8f9aecd233463da6a4ea55f5f88fc5841718c013f3e2a7941350d6130f1dc149"
              sha256 cellar: :any_skip_relocation, monterey:      "5334dd344986e46b2aa4f0471cac7b0914bd7de7cb890a34415771788d03f2ac"
              sha256 cellar: :any_skip_relocation, big_sur:       "a0af7dcbb5c83f6f3f7ecd507c2d352c1a018f894d51ad241ce8492fa598010f"
            end

            def install
              (prefix/"foo"/"test").write("test") if build.with? "foo"
              prefix.install Dir["*"]
              (buildpath/"test.c").write \
              "#include <stdio.h>\\nint main(){printf(\\"test\\");return 0;}"
              bin.mkpath
              system ENV.cc, "test.c", "-o", bin/"test"
            end



            # something here

          end
        RUBY
      end
    end

    context "with --keep-old" do
      before do
        commit_testball(bottle_block: <<~RUBY)

          bottle do
            sha256 cellar: :any, sonoma: "6971b6eebf4c00eaaed72a1104a49be63861eabc95d679a0c84040398e320059"
          end
        RUBY
      end

      let(:expected_output) do
        Regexp.new(<<~'EOS')
          ==> testball
            bottle do
              sha256 cellar: :any_skip_relocation, arm64_big_sur: "8f9aecd233463da6a4ea55f5f88fc5841718c013f3e2a7941350d6130f1dc149"
              sha256 cellar: :any,                 sonoma:        "6971b6eebf4c00eaaed72a1104a49be63861eabc95d679a0c84040398e320059"
              sha256 cellar: :any_skip_relocation, monterey:      "5334dd344986e46b2aa4f0471cac7b0914bd7de7cb890a34415771788d03f2ac"
              sha256 cellar: :any_skip_relocation, big_sur:       "a0af7dcbb5c83f6f3f7ecd507c2d352c1a018f894d51ad241ce8492fa598010f"
            end
          \[master [0-9a-f]{4,40}\] testball: update 1\.0 bottle\.
           1 file changed, 4 insertions\(\+\), 1 deletion\(\-\)
        EOS
      end

      it "updates the bottle block in a formula that already has a bottle block when using --keep-old",
         :aggregate_failures do
        expect { merge_bottles("--keep-old") }.to output(expected_output).to_stdout
                                                                         .and not_to_output.to_stderr.and be_a_success
        expect((core_tap.path/"Formula/testball.rb").read).to eq <<~RUBY
          class Testball < Formula
            desc "Some test"
            homepage "https://brew.sh/testball"
            url "file://#{tarball}"
            sha256 "#{tarball.sha256}"

            option "with-foo", "Build with foo"

            bottle do
              sha256 cellar: :any_skip_relocation, arm64_big_sur: "8f9aecd233463da6a4ea55f5f88fc5841718c013f3e2a7941350d6130f1dc149"
              sha256 cellar: :any,                 sonoma:        "6971b6eebf4c00eaaed72a1104a49be63861eabc95d679a0c84040398e320059"
              sha256 cellar: :any_skip_relocation, monterey:      "5334dd344986e46b2aa4f0471cac7b0914bd7de7cb890a34415771788d03f2ac"
              sha256 cellar: :any_skip_relocation, big_sur:       "a0af7dcbb5c83f6f3f7ecd507c2d352c1a018f894d51ad241ce8492fa598010f"
            end

            def install
              (prefix/"foo"/"test").write("test") if build.with? "foo"
              prefix.install Dir["*"]
              (buildpath/"test.c").write \
              "#include <stdio.h>\\nint main(){printf(\\"test\\");return 0;}"
              bin.mkpath
              system ENV.cc, "test.c", "-o", bin/"test"
            end



            # something here

          end
        RUBY
      end
    end

    context "with matching platform bottles" do
      around do |example|
        Dir.mktmpdir { |dir| Dir.chdir(dir) { example.run } }
      end

      let(:bottle_json_paths) do
        commit_testball
        ["arm64_big_sur", "big_sur"].map do |tag|
          Pathname("testball--1.0.#{tag}.bottle.tar.gz").write("test")
          write_bottle_fixture(tag, sbom: { "packages" => [{ "SPDXID" => "SPDXRef-#{tag}" }] })
        end
      end

      let(:all_bottle) { JSON.parse(Pathname("testball--1.0.all.bottle.json").read).dig("testball", "bottle") }

      def expect_all_bottle
        expect { brew "bottle", "--merge", "--write", "--no-commit", *bottle_json_paths }
          .to output(/sha256 cellar: :any_skip_relocation, all: "#{bottle_sha256}"/).to_stdout
          .and not_to_output.to_stderr.and be_a_success
      end

      it "writes a single tag and a top-level cellar", :aggregate_failures do
        expect_all_bottle
        expect(all_bottle["cellar"]).to eq("any_skip_relocation")
        expect(all_bottle["tags"].keys).to eq(["all"])
        expect(all_bottle.dig("tags", "all")).not_to have_key("cellar")
      end

      it "includes both platforms in the SBOM and writes the bottle", :aggregate_failures do
        expect_all_bottle
        tag = all_bottle.dig("tags", "all")
        expect(tag).to include({
          "filename"       => "testball-1.0.all.bottle.tar.gz",
          "local_filename" => "testball--1.0.all.bottle.tar.gz",
          "sha256"         => bottle_sha256,
        })
        expect(tag.dig("sbom", "tags").keys).to contain_exactly("arm64_big_sur", "big_sur")
        expect(Pathname("testball--1.0.all.bottle.tar.gz")).to exist
      end
    end

    context "with an existing all bottle" do
      before do
        commit_testball(bottle_block: <<~RUBY)

          bottle do
            sha256 cellar: :any_skip_relocation, all: "d7b9f4e8bf83608b71fe958a99f19f2e5e68bb2582965d32e41759c24f1aef97"
          end
        RUBY
      end

      let(:merge_options) { { tags: %w[arm64_big_sur big_sur], env: { "GITHUB_EVENT_PATH" => nil } } }

      it "merges when an all bottle cannot be created", :aggregate_failures do
        expect { merge_bottles("--no-commit", **merge_options) }
          .to output(/sha256 cellar: :any_skip_relocation, arm64_big_sur:/).to_stdout
          .and not_to_output.to_stderr.and be_a_success
        formula_contents = (core_tap.path/"Formula/testball.rb").read
        expect(formula_contents).to include("big_sur:").and exclude("all:")
      end
    end

    context "when an all bottle cannot be created" do
      before do
        core_tap.path.cd do
          system "git", "-c", "init.defaultBranch=master", "init"
          setup_test_formula "testball", bottle_block: <<~RUBY

            bottle do
              sha256 cellar: :any_skip_relocation, all: "d7b9f4e8bf83608b71fe958a99f19f2e5e68bb2582965d32e41759c24f1aef97"
            end
          RUBY
          system "git", "add", "--all"
          system "git", "commit", "-m", "testball 0.1"
        end

        github_event_path = mktmpdir/"github_event.json"
        github_event_path.write({
          "inputs"     => { "pull_request" => "12345" },
          "repository" => { "full_name" => "Homebrew/homebrew-core" },
        }.to_json)
        ENV["GITHUB_EVENT_PATH"] = github_event_path.to_s
      end

      it "warns the dispatched pull request", :aggregate_failures do
        expect(GitHub).to receive(:create_issue_comment)
          .with("Homebrew/homebrew-core", "12345", /should have had an `:all` bottle/)
        expect do
          described_class.new(["--merge",
                               "#{TEST_TMPDIR}/testball-1.0.arm64_big_sur.bottle.json",
                               "#{TEST_TMPDIR}/testball-1.0.big_sur.bottle.json"]).run
        end.to output(/arm64_big_sur:/).to_stdout_from_any_process
      end
    end

    context "with padded bottles" do
      let(:bottle_json_paths) do
        commit_testball

        ["arm64_big_sur", "arm64_monterey"].map do |tag|
          write_bottle_fixture(tag, cellar: Homebrew::DEFAULT_MACOS_ARM_CELLAR, tab: { "padded_prefix" => true })
        end
      end

      it "does not collapse them into an all bottle" do
        expect { brew "bottle", "--merge", *bottle_json_paths }.to(
          output(/\A(?!.* all:)(?=.*sha256 arm64_big_sur:)(?=.*sha256 arm64_monterey:)/m).to_stdout
            .and(not_to_output.to_stderr)
            .and(be_a_success),
        )
      end
    end
  end

  describe "#write_bottle_json" do
    subject(:command) { described_class.new(["--merge", "test.json"]) }

    it "writes JSON to a new bottle file" do
      path = mktmpdir/"test.bottle.json"
      command.write_bottle_json(path.to_s, '{"bottle":{}}')

      expect(path.read).to eq('{"bottle":{}}')
    end

    it "replaces a dangling symlink without creating its target" do
      path = mktmpdir/"test.bottle.json"
      target = path.dirname/"missing"
      path.make_symlink(target)
      command.write_bottle_json(path.to_s, '{"bottle":{}}')

      expect([path.symlink?, path.read, target.exist?]).to eq([false, '{"bottle":{}}', false])
    end

    context "without overwriting another hard link" do
      let(:path) { mktmpdir/"test.bottle.json" }

      it "replaces the destination" do
        path.write("old bottle")
        previous = path.dirname/"previous.bottle.json"
        File.link(path, previous)
        command.write_bottle_json(path.to_s, '{"bottle":{}}')

        expect([path.read, previous.read]).to eq(['{"bottle":{}}', "old bottle"])
      end
    end
  end

  describe "#warn_missing_all_bottle" do
    subject(:command) { described_class.new(["--merge", "test.json"]) }

    let(:event_path) { mktmpdir/"event.json" }

    before do
      ENV["GITHUB_EVENT_PATH"] = event_path.to_s
    end

    it "posts the formula and platform diagnostics on the triggering pull request" do
      event_path.write({ repository: { full_name: "Homebrew/homebrew-core" }, pull_request: { number: 123 } }.to_json)

      expect(GitHub).to receive(:create_issue_comment)
        .with("Homebrew/homebrew-core", 123,
              include("foo should have had an `:all` bottle", '"sha256": "abc123"'))

      command.warn_missing_all_bottle("foo", [{ "sha256" => "abc123" }])
    end

    it "does nothing outside GitHub Actions" do
      ENV.delete("GITHUB_EVENT_PATH")

      expect(GitHub).not_to receive(:create_issue_comment)

      command.warn_missing_all_bottle("foo", [])
    end

    it "ignores events without a pull request" do
      event_path.write({ repository: { full_name: "Homebrew/homebrew-core" } }.to_json)

      expect(GitHub).not_to receive(:create_issue_comment)

      command.warn_missing_all_bottle("foo", [])
    end

    it "warns when the event file is missing" do
      expect { command.warn_missing_all_bottle("foo", []) }
        .to output(/Failed to post missing `:all` bottle warning/).to_stderr
    end

    it "warns when the event file is malformed" do
      event_path.write("{")

      expect { command.warn_missing_all_bottle("foo", []) }
        .to output(/Failed to post missing `:all` bottle warning/).to_stderr
    end

    it "warns when GitHub rejects the comment" do
      event_path.write({ repository: { full_name: "Homebrew/homebrew-core" }, pull_request: { number: 123 } }.to_json)
      allow(GitHub).to receive(:create_issue_comment).and_raise(GitHub::API::Error, "API unavailable")

      expect { command.warn_missing_all_bottle("foo", []) }
        .to output(/Failed to post missing `:all` bottle warning.*API unavailable/).to_stderr
    end
  end

  describe "bottle_cmd" do
    subject(:homebrew) { described_class.new(["foo"]) }

    context "with a Big Sur bottle" do
      let(:path) do
        json = stub_hash(
          name:           "hello",
          version:        "1.0",
          path:           "/home/hello.rb",
          cellar:         "any_skip_relocation",
          os:             "big_sur",
          filename:       "hello-1.0.big_sur.bottle.tar.gz",
          local_filename: "hello--1.0.big_sur.bottle.tar.gz",
          sha256:         "a0af7dcbb5c83f6f3f7ecd507c2d352c1a018f894d51ad241ce8492fa598010f",
        )
        write_test_file(mktmpdir/"hello--1.0.big_sur.bottle.json", json)
      end

      specify "parses the filename from the JSON file" do
        expect(homebrew.parse_json_files([path.to_s]).first["hello"]["bottle"]["tags"]["big_sur"]["filename"])
          .to eq("hello-1.0.big_sur.bottle.tar.gz")
      end
    end

    describe "::merge_json_files" do
      let(:bottles) do
        [
          ["hello", "1.0", "big_sur", "any_skip_relocation",
           "a0af7dcbb5c83f6f3f7ecd507c2d352c1a018f894d51ad241ce8492fa598010f"],
          ["hello", "1.0", "monterey", "any_skip_relocation",
           "5334dd344986e46b2aa4f0471cac7b0914bd7de7cb890a34415771788d03f2ac"],
          ["unzip", "2.0", "big_sur", "any_skip_relocation",
           "16cf230afdfcb6306c208d169549cf8773c831c8653d2c852315a048960d7e72"],
          ["unzip", "2.0", "monterey", "any",
           "d9cc50eec8ac243148a121049c236cba06af4a0b1156ab397d0a2850aa79c137"],
        ]
      end

      let(:files) do
        bottles.map do |name, version, os, cellar, sha256|
          JSON.parse stub_hash(
            name:, version:, os:, cellar:, sha256:,
            path: "/home/#{name}.rb",
            filename: "#{name}-#{version}.#{os}.bottle.tar.gz",
            local_filename: "#{name}--#{version}.#{os}.bottle.tar.gz"
          )
        end
      end

      it "merges bottle tags by formula and moves the cellar to each tag" do
        merged = homebrew.merge_json_files(files)

        bottles.each do |name, version, os, cellar, sha256|
          expect(merged.dig(name, "bottle", "tags", os)).to eq(
            "cellar"         => cellar,
            "filename"       => "#{name}-#{version}.#{os}.bottle.tar.gz",
            "local_filename" => "#{name}--#{version}.#{os}.bottle.tar.gz",
            "sha256"         => sha256,
          )
        end
      end

      # TODO: add deduplication tests e.g.
      #       it "deduplicates JSON files with matching macOS checksums"
      #       it "deduplicates JSON files with matching OS checksums" do
    end

    describe "#merge_bottle_spec" do
      it "allows new bottle hash to be empty" do
        valid_keys = [:root_url, :cellar, :rebuild, :sha256]
        old_spec = BottleSpecification.new
        old_spec.sha256(big_sur: "f59bc65c91e4e698f6f050e1efea0040f57372d4dcf0996cbb8f97ced320403b")
        expect { homebrew.merge_bottle_spec(valid_keys, old_spec, {}) }.not_to raise_error
      end

      it "drops a manifest digest that the merged bottles make stale" do
        old_spec = BottleSpecification.new
        old_spec.manifest_sha256("c847599789efade500c448e8b302fc9a3f985e1e4370e91b339b839b2205d984")
        expect(homebrew.merge_bottle_spec([:manifest_sha256], old_spec, {})).to eq [[], []]
      end

      it "checks for conflicting root URL" do
        old_spec = BottleSpecification.new
        old_spec.root_url("https://failbrew.bintray.com/bottles")
        new_hash = { "root_url" => "https://testbrew.bintray.com/bottles" }
        expect(homebrew.merge_bottle_spec([:root_url], old_spec, new_hash)).to eq [
          ['root_url: old: "https://failbrew.bintray.com/bottles", new: "https://testbrew.bintray.com/bottles"'],
          [],
        ]
      end

      it "checks for conflicting rebuild number" do
        old_spec = BottleSpecification.new
        old_spec.rebuild(1)
        new_hash = { "rebuild" => 2 }
        expect(homebrew.merge_bottle_spec([:rebuild], old_spec, new_hash)).to eq [
          ['rebuild: old: "1", new: "2"'],
          [],
        ]
      end
    end

    describe "#merge_bottle_spec with conflicting checksums" do
      let!(:old_spec) { BottleSpecification.new }

      let(:old_sequoia_sha256) { "109c0cb581a7b5d84da36d84b221fb9dd0f8a927b3044d82611791c9907e202e" }

      before do
        old_spec.sha256(sequoia: old_sequoia_sha256)
        old_spec.sha256(sonoma: "7571772bf7a0c9fe193e70e521318b53993bee6f351976c9b6e01e00d13d6c3f")
      end

      it "detects the conflict" do
        new_sequoia_sha256 = "ec6d7f08412468f28dee2be17ad8cd8b883b16b34329efcecce019b8c9736428"
        new_hash = { "tags" => { "sequoia" => { "sha256" => new_sequoia_sha256 } } }
        expected_checksum_hash = { sonoma: "7571772bf7a0c9fe193e70e521318b53993bee6f351976c9b6e01e00d13d6c3f" }
        expected_checksum_hash[:cellar] = Homebrew::DEFAULT_MACOS_CELLAR
        expect(homebrew.merge_bottle_spec([:sha256], old_spec, new_hash)).to eq [
          ["sha256 sequoia: old: #{old_sequoia_sha256.inspect}, new: #{new_sequoia_sha256.inspect}"],
          [expected_checksum_hash],
        ]
      end

      it "detects a conflicting cellar for a matching checksum" do
        new_hash = { "tags" => { "sequoia" => { "sha256" => old_sequoia_sha256, "cellar" => "any" } } }

        expect(homebrew.merge_bottle_spec([:sha256], old_spec, new_hash).first)
          .to eq(["cellar sequoia: old: #{Homebrew::DEFAULT_MACOS_CELLAR.inspect}, new: \"any\""])
      end
    end

    describe "::generate_sha256_line" do
      it "generates a string without cellar" do
        expect(homebrew.generate_sha256_line(:sequoia, "deadbeef", nil, 0, 10)).to eq(
          <<~RUBY.chomp,
            sha256 sequoia:  "deadbeef"
          RUBY
        )
      end

      it "generates a string with cellar symbol" do
        expect(homebrew.generate_sha256_line(:sequoia, "deadbeef", :any, 14, 24)).to eq(
          <<~RUBY.chomp,
            sha256 cellar: :any, sequoia:  "deadbeef"
          RUBY
        )
      end

      it "generates a string with default cellar path" do
        expect(homebrew.generate_sha256_line(:sequoia, "deadbeef", Homebrew::DEFAULT_LINUX_CELLAR, 0, 10)).to eq(
          <<~RUBY.chomp,
            sha256 sequoia:  "deadbeef"
          RUBY
        )
      end

      it "generates a string with non-default cellar path" do
        expect(homebrew.generate_sha256_line(:sequoia, "deadbeef", "/home/test", 22, 32)).to eq(
          <<~RUBY.chomp,
            sha256 cellar: "/home/test", sequoia:  "deadbeef"
          RUBY
        )
      end

      it "generates a string without cellar with offsets" do
        expect(homebrew.generate_sha256_line(:sequoia, "deadbeef", nil, 0, 15)).to eq(
          <<~RUBY.chomp,
            sha256 sequoia:       "deadbeef"
          RUBY
        )
      end

      it "generates a string with cellar symbol with offsets" do
        expect(homebrew.generate_sha256_line(:sequoia, "deadbeef", :any, 20, 35)).to eq(
          <<~RUBY.chomp,
            sha256 cellar: :any,       sequoia:       "deadbeef"
          RUBY
        )
      end

      it "generates a string with default cellar path with offsets" do
        expect(homebrew.generate_sha256_line(:sequoia, "deadbeef", Homebrew::DEFAULT_LINUX_CELLAR, 14, 30)).to eq(
          <<~RUBY.chomp,
            sha256               sequoia:        "deadbeef"
          RUBY
        )
      end

      it "generates a string with non-default cellar path with offsets" do
        expect(homebrew.generate_sha256_line(:sequoia, "deadbeef", "/home/test", 25, 36)).to eq(
          <<~RUBY.chomp,
            sha256 cellar: "/home/test",    sequoia:   "deadbeef"
          RUBY
        )
      end
    end

    describe "::bottle_output" do
      let(:bottle) { BottleSpecification.new }

      it "omits a padded bottle's tag-default cellar" do
        bottle = BottleSpecification.new
        bottle.sha256(cellar:      Homebrew::DEFAULT_MACOS_ARM_CELLAR,
                      arm64_tahoe: "109c0cb581a7b5d84da36d84b221fb9dd0f8a927b3044d82611791c9907e202e")

        expect(homebrew.bottle_output(bottle, nil)).to include("sha256 arm64_tahoe:")
      end

      it "quotes the cellar as a Ruby string when aligning tags" do
        bottle.sha256(cellar: %Q(/marker"\#{value}), monterey: "a" * 64)

        expect(homebrew.bottle_output(bottle, nil)).to include('sha256 cellar: "/marker\"\#{value}", monterey:')
      end

      it "quotes the root URL as a Ruby string" do
        bottle.root_url(%Q(https://example.com/"\#{value}))
        bottle.sha256(monterey: "a" * 64)

        expect(homebrew.bottle_output(bottle, nil)).to include('root_url "https://example.com/\"\#{value}"')
      end

      it "includes a custom root_url" do
        bottle.root_url("https://example.com")
        bottle.sha256(monterey: "109c0cb581a7b5d84da36d84b221fb9dd0f8a927b3044d82611791c9907e202e")

        expect(homebrew.bottle_output(bottle, nil)).to eq(
          <<-RUBY,
  bottle do
    root_url "https://example.com"
    sha256 monterey: "109c0cb581a7b5d84da36d84b221fb9dd0f8a927b3044d82611791c9907e202e"
  end
          RUBY
        )
      end

      it "includes download strategy for custom root_url" do
        bottle.root_url("https://example.com")
        bottle.sha256(monterey: "109c0cb581a7b5d84da36d84b221fb9dd0f8a927b3044d82611791c9907e202e")

        expect(homebrew.bottle_output(bottle, "ExampleStrategy")).to eq(
          <<-RUBY,
  bottle do
    root_url "https://example.com",
      using: ExampleStrategy
    sha256 monterey: "109c0cb581a7b5d84da36d84b221fb9dd0f8a927b3044d82611791c9907e202e"
  end
          RUBY
        )
      end
    end
  end

  describe "bottling an installed formula" do
    let(:directory) { mktmpdir }

    before { allow(Utils::GemSetup).to receive(:install_bundler_gems!) }

    def write_testball(content = "")
      write_test_file(CoreTap.instance.new_formula_path("testball"), <<~RUBY)
        class Testball < Formula
          url "https://brew.sh/testball-0.1.tar.gz"
          #{content}
        end
      RUBY
      CoreTap.instance.clear_cache
      Formula["testball"]
    end

    def install_keg(formula, built_as_bottle: true)
      formula.libexec.mkpath
      tab = Tab.create(formula)
      tab.built_as_bottle = built_as_bottle
      tab.write
      formula
    end

    def bottle_testball(*flags)
      directory.cd { described_class.new([*flags, "testball"]).run }
    end

    def bottle_keg(formula, runtime_names: [formula.name])
      described_class.new(["testball"]).bottle_keg(
        formula, Keg.new(formula.prefix), CoreTap.instance, directory/"testball.tar.gz", directory/"testball.tar",
        padded: false, runtime_names:
      )
    end

    def bottle_tag_json
      JSON.parse(directory.glob("testball--0.1.*.bottle.json").fetch(0).read)
          .dig("testball", "bottle", "tags", Utils::Bottles.tag.to_s)
    end

    it "archives only JSON metadata for a stable core formula", :aggregate_failures do
      f = install_keg(write_testball('test { raise "test code" }'))
      write_test_file(f.prefix/".brew/testball.rb", f.path.read)
      expect { bottle_testball("--no-rebuild") }.to output(/bottle\.tar\.gz/).to_stdout

      bottle = directory.glob("testball--0.1.*.bottle.tar.gz").fetch(0)
      files = Utils.popen_read("tar", "-tf", bottle).lines(chomp: true)
      expect(files.grep(%r{/\.brew/testball\.})).to eq(["testball/0.1/.brew/testball.json"])
      expect(Utils::Bottles.formula_contents(bottle, name: f.name)).not_to include("test code")
      expect(Formulary.from_bottle(bottle).pkg_version).to eq(f.pkg_version)
    end

    it "keeps the portable recipe when bottling an all bottle" do
      f = install_keg(write_testball(%Q(bottle { sha256 cellar: :any_skip_relocation, all: "#{"a" * 64}" })))
      source = write_test_file(f.prefix/".brew/testball.rb",
                               Utils::Bottles.without_bottle_stanza(f.path.read, "Testball"))
      bottle_testball("--no-rebuild")
      expect(source).to exist
    end

    it "refuses to archive installed JSON for another version" do
      f = install_keg(write_testball)
      data = JSON.parse(Formulary::InstalledJSON.generate(f))
      write_test_file(f.prefix/".brew/testball.json", data.merge("version" => "2.0").to_json)

      expect { bottle_testball("--no-rebuild") }.to raise_error(/Installed formula version/)
    end

    it "refuses to archive conflicting installed recipes", :aggregate_failures do
      f = install_keg(write_testball)
      ruby = write_test_file(f.prefix/".brew/testball.rb", f.path.read)
      json = write_test_file(ruby.sub_ext(".json"), '{"installed_formula":1}')
      expect { bottle_testball("--no-rebuild") }.to raise_error(/Multiple installed recipes/)
      expect([ruby, json]).to all(exist)
    end

    it "refuses to replace an older installed recipe with a different build", :aggregate_failures do
      f = install_keg(write_testball)
      source = write_test_file(f.prefix/".brew/testball.rb", f.path.read.sub("0.1", "0.0"))
      expect { bottle_testball("--no-rebuild") }.to raise_error(/Rebuild before bottling/)
      expect(source.read).to include("0.0")
    end

    it "fails for a formula that is not installed", :aggregate_failures do
      write_testball

      expect { bottle_testball }.to output("Error: Formula not installed or up-to-date: testball\n").to_stderr
      expect(Homebrew).to have_failed
    end

    it "fails for a formula that was not installed with `--build-bottle`", :aggregate_failures do
      install_keg(write_testball, built_as_bottle: false)

      expect { bottle_testball }
        .to output("Error: Formula was not installed with `--build-bottle`: testball\n").to_stderr
      expect(Homebrew).to have_failed
    end

    context "with a formula outside any tap" do
      let(:tapless_formula) do
        install_keg(formula("testball", path: mktmpdir/"testball.rb", url: "https://brew.sh/testball-0.1.tar.gz"))
      end

      def bottle_tapless_formula(*flags)
        command = described_class.new(["--no-rebuild", *flags, "testball"])
        allow(command.args.named).to receive(:to_resolved_formulae).with(uniq: false).and_return([tapless_formula])
        directory.cd { command.run }
      end

      it "fails by default", :aggregate_failures do
        expect { bottle_tapless_formula }
          .to output("Error: Formula not from core or any installed taps: testball\n").to_stderr
        expect(Homebrew).to have_failed
      end

      it "fails without a stable version", :aggregate_failures do
        allow(tapless_formula).to receive(:stable).and_return(nil)

        expect { bottle_tapless_formula("--force-core-tap") }
          .to output("Error: Formula has no stable version: testball\n").to_stderr
        expect(Homebrew).to have_failed
      end

      it "bottles it as a core formula with `--force-core-tap`" do
        expect { bottle_tapless_formula("--force-core-tap") }
          .to output(%r{^\./testball--0\.1\..+\.bottle\.tar\.gz$}).to_stdout
      end
    end

    context "with a local bottle and `--json`" do
      let(:bottle_file) { directory/"testball--0.1.x86_64_linux.bottle.1.tar.gz" }

      def bottle_local_bottle(*flags, receipt: { built_prefix: "/opt/custom", source: { tap: "homebrew/core" } })
        members = { ".brew/testball.rb" => CoreTap.instance.new_formula_path("testball").read }
        members["INSTALL_RECEIPT.json"] = receipt.to_json if receipt
        Zlib::GzipWriter.open(bottle_file.to_s) do |gzip|
          Gem::Package::TarWriter.new(gzip) do |tar|
            members.each do |member, content|
              tar.add_file_simple("testball/0.1/#{member}", 0644, content.bytesize) { |file| file.write(content) }
            end
          end
        end
        command = described_class.new(["--json", *flags, bottle_file.to_s])
        allow(command.args.named).to receive(:to_resolved_formulae).with(uniq: false)
                                                                   .and_return([Formulary.from_bottle(bottle_file)])
        directory.cd { command.run }
      end

      it "describes the bottle using its filename, its receipt and the formula's bottle block" do
        write_testball(<<~RUBY)
          bottle do
            sha256 cellar: "/opt/custom/Cellar", x86_64_linux: "#{"0" * 64}"
          end
        RUBY

        bottle_local_bottle

        bottle_json = JSON.parse((directory/"testball--0.1.x86_64_linux.bottle.json").read).dig("testball", "bottle")
        expect(bottle_json).to include(
          "cellar"  => "/opt/custom/Cellar",
          "rebuild" => 1,
          "tags"    => {
            "x86_64_linux" => include(
              "filename"       => "testball-0.1.x86_64_linux.bottle.1.tar.gz",
              "local_filename" => "testball--0.1.x86_64_linux.bottle.1.tar.gz",
              "sha256"         => bottle_file.sha256,
              "tab"            => include("built_prefix" => "/opt/custom"),
              "all_files"      => nil,
            ),
          },
        )
      end

      it "does not transfer shorter-prefix verification to a different archive" do
        write_testball(<<~RUBY)
          bottle do
            sha256 cellar: :any_shorter, x86_64_linux: "#{"0" * 64}"
          end
        RUBY

        bottle_local_bottle(receipt: { source: { tap: "homebrew/core" } })

        json = JSON.parse((directory/"testball--0.1.x86_64_linux.bottle.json").read)
        expect(json.dig("testball", "bottle", "cellar")).to eq(Homebrew::DEFAULT_LINUX_CELLAR)
      end

      it "fails for a bottle without an installation receipt" do
        write_testball

        expect { bottle_local_bottle("--force-core-tap", receipt: nil) }
          .to raise_error("This bottle does not contain the file INSTALL_RECEIPT.json: #{bottle_file}")
      end

      it "fails when the formula has no bottle for the tag of the local bottle" do
        write_testball

        expect { bottle_local_bottle }.to raise_error("No bottle specification for x86_64_linux")
      end
    end

    it "records the executables of the keg in the bottle JSON" do
      testball = install_keg(write_testball)
      testball.bin.mkpath
      (testball.bin/"tool").write("#!/bin/sh\n")
      FileUtils.chmod "+x", testball.bin/"tool"

      bottle_testball("--no-rebuild", "--json")

      expect(bottle_tag_json).to include("path_exec_files" => ["bin/tool"], "all_files" => include("bin/tool"))
    end

    context "with a keg whose binary refers to the keg" do
      let(:testball) { install_keg(write_testball) }
      let(:raw_prefix) { testball.libexec/"raw-prefix" }

      it "lists the file and the strings that prevent relocation with `--verbose`" do
        raw_prefix.binwrite("\0#{testball.libexec}\0")

        expect { bottle_testball("--no-rebuild", "--verbose") }
          .to output(a_string_including("#{raw_prefix}\n --> match '#{testball.libexec}' at offset 0x1\n")).to_stdout
          .and output(/^Warning: String '#{Regexp.escape(HOMEBREW_CELLAR.to_s)}' still exists in these files:$/)
          .to_stderr
      end

      it "only lists the first matches in a file with `--verbose`" do
        matches = Array.new(Homebrew::DevCmd::Bottle::MAXIMUM_STRING_MATCHES + 1, testball.libexec.to_s)
        raw_prefix.binwrite("\0#{matches.join("\0")}\0")

        expect { bottle_testball("--no-rebuild", "--verbose") }
          .to output(/^Only the first 100 matches were output\.$/).to_stdout
      end
    end

    context "with a keg that has an absolute symlink to the prefix" do
      let(:testball) { install_keg(write_testball) }

      before { FileUtils.ln_s HOMEBREW_PREFIX, testball.libexec/"prefix" }

      it "does not mark the bottle as relocatable" do
        expect(bottle_keg(testball).relocatable).to be(false)
      end

      it "names the symlink with `--verbose`" do
        expect { bottle_testball("--no-rebuild", "--verbose") }
          .to output(a_string_including("  #{testball.libexec}/prefix -> #{HOMEBREW_PREFIX}\n")).to_stdout
          .and output(/^Warning: Absolute symlink starting with #{Regexp.escape(HOMEBREW_PREFIX.to_s)}:$/).to_stderr
      end
    end

    context "when the prefix is `/usr/local`" do
      let(:testball) { install_keg(write_testball) }

      before { stub_const("HOMEBREW_PREFIX", Pathname("/usr/local")) }

      it "does not mark a keg with an absolute symlink to the prefix as relocatable" do
        FileUtils.ln_s "/usr/local", testball.libexec/"prefix"

        expect(bottle_keg(testball).relocatable).to be(false)
      end

      it "does not mark a keg that refers to `etc` as relocatable when its tap disables the new relocation" do
        (testball.libexec/"tool").binwrite("\0/usr/local/etc\0")
        allow(File).to receive(:exist?).and_call_original
        allow(File).to receive(:exist?).with("/usr/local/etc").and_return(true)
        allow(CoreTap.instance).to receive(:disabled_new_usr_local_relocation_formulae).and_return(["testball"])

        expect(bottle_keg(testball).relocatable).to be(false)
      end
    end

    it "treats references to the `libexec` of a Go dependency as relocatable" do
      testball = install_keg(write_testball('depends_on "go" => :build'))
      go_libexec = HOMEBREW_CELLAR/"go/1.26.0/libexec"
      go_libexec.mkpath
      (testball.libexec/"tool").binwrite("\0#{go_libexec}\0")

      expect(bottle_keg(testball, runtime_names: []).relocatable).to be(true)
    end

    it "refuses to bottle a keg that refers to the Homebrew repository" do
      testball = install_keg(write_testball)
      (testball.libexec/"tool").binwrite("\0#{testball.path}\0")

      expect { bottle_testball("--no-rebuild") }
        .to raise_error(SystemExit)
        .and output(/^Error: Bottle contains non-relocatable reference to #{Regexp.escape(HOMEBREW_LIBRARY.to_s)}!$/)
        .to_stderr
    end

    it "refuses to change the root URL of an existing bottle block with `--keep-old`", :aggregate_failures do
      install_keg(write_testball(<<~RUBY))
        bottle do
          root_url "https://example.com/old"
          sha256 cellar: :any_skip_relocation, arm64_tahoe: "#{"a" * 64}"
        end
      RUBY

      expect { bottle_testball("--keep-old", "--root-url=https://example.com/new") }
        .to raise_error(SystemExit)
        .and output(%r{^root_url: old: "https://example\.com/old", new: "https://example\.com/new"$}).to_stderr
      expect(directory.glob("*.bottle.tar.gz")).to be_empty
    end

    it "removes a partial bottle when interrupted", :aggregate_failures do
      install_keg(write_testball)
      allow(Utils::Gzip).to receive(:compress_with_options) do |_, output:, **|
        output.write("partial bottle")
        raise Interrupt
      end

      expect { bottle_testball("--no-rebuild") }.to raise_error(Interrupt)
      expect(directory.glob("*.bottle.tar.gz")).to be_empty
    end

    context "when `HOMEBREW_BOTTLE_SUDO_PURGE` is set" do
      subject(:command) { described_class.new(["--no-rebuild", "testball"]) }

      let(:purge) { ["/usr/bin/sudo", "--non-interactive", "/usr/sbin/purge"] }

      before do
        install_keg(write_testball)
        ENV["HOMEBREW_BOTTLE_SUDO_PURGE"] = "1"
      end

      it "purges the disk cache before and after each archiving step" do
        allow(SystemCommand).to receive(:sudo_available?).and_return(true)

        expect(command).to receive(:system).with(*purge).exactly(3).times

        directory.cd { command.run }
      end

      it "does not purge the disk cache without `sudo`" do
        allow(SystemCommand).to receive(:sudo_available?).and_return(false)

        expect(command).not_to receive(:system)

        directory.cd { command.run }
      end
    end

    context "with `--only-json-tab`" do
      let(:gnu_tar) { formula("gnu-tar", url: "https://brew.sh/gnu-tar-1.0.tar.gz") }

      before do
        install_keg(write_testball)
        allow(Formula).to receive(:[]).and_call_original
        allow(Formula).to receive(:[]).with("gnu-tar").and_raise(FormulaUnavailableError.new("gnu-tar"))
      end

      def stub_gnu_tar
        allow(Formula).to receive(:[]).with("gnu-tar").and_return(gnu_tar)
        allow(gnu_tar).to receive(:ensure_installed!)
        allow(SystemCommand).to receive(:safe_system) do |*, args:|
          Kernel.system("tar", "--create", *args.last(3).map(&:to_s))
        end
      end

      it "writes the tab to the JSON file instead of the bottle", :aggregate_failures do
        bottle_testball("--no-rebuild", "--json", "--only-json-tab")

        expect(Utils::Bottles.receipt_path(directory.glob("*.bottle.tar.gz").fetch(0))).to be_nil
        expect(bottle_tag_json.fetch("tab")).to include("runtime_dependencies" => [])
      end

      it "restores the tab of the keg" do
        bottle_testball("--no-rebuild", "--json", "--only-json-tab")

        expect(HOMEBREW_CELLAR/"testball/0.1"/AbstractTab::FILENAME).to exist
      end

      it "installs GNU tar when its formula is available" do
        stub_gnu_tar

        expect(gnu_tar).to receive(:ensure_installed!).with(reason: "bottling").at_least(:once)

        bottle_testball("--no-rebuild", "--json", "--only-json-tab")
      end

      it "archives the keg reproducibly with GNU tar when its formula is available", :every_os do
        stub_gnu_tar

        expect(SystemCommand).to receive(:safe_system).with(
          a_string_matching(%r{\A#{Regexp.escape(gnu_tar.opt_bin.to_s)}/g?tar\z}), "--create", "--numeric-owner",
          args: array_including("--sort=name", "--owner=0", "--group=0", "--format=pax")
        ) { |*, args:| Kernel.system("tar", "--create", *args.last(3).map(&:to_s)) }

        bottle_testball("--no-rebuild", "--json", "--only-json-tab")
      end
    end
  end

  describe "#bottle_rebuild" do
    subject(:command) { described_class.new(["testball"]) }

    let(:testball) { formula("testball", url: "https://brew.sh/testball-1.0.tar.gz") }
    let(:formula_versions) { instance_double(FormulaVersions, formula_at_revision: nil) }

    before { allow(FormulaVersions).to receive(:new).with(testball).and_return(formula_versions) }

    def stub_upstream_formula(version)
      upstream_formula = formula("testball", url: "https://brew.sh/testball-#{version}.tar.gz")
      upstream_formula.bottle_specification.rebuild(1)
      allow(formula_versions).to receive(:formula_at_revision).with("origin/HEAD").and_yield(upstream_formula)
    end

    it "increments the rebuild of the upstream bottle for the same version" do
      stub_upstream_formula("1.0")

      expect(command.bottle_rebuild(testball)).to eq(2)
    end

    it "uses a zero rebuild for a version that differs from upstream" do
      stub_upstream_formula("0.9")

      expect(command.bottle_rebuild(testball)).to eq(0)
    end

    it "uses a zero rebuild for a formula that is not upstream" do
      expect(command.bottle_rebuild(testball)).to eq(0)
    end

    it "keeps the rebuild of the formula's bottle block with `--keep-old`" do
      testball.bottle_specification.rebuild(3)

      expect(described_class.new(["--keep-old", "testball"]).bottle_rebuild(testball)).to eq(3)
    end
  end

  it "uses a zero rebuild when requested" do
    cmd = described_class.new(["--no-rebuild", "testball"])
    expect(cmd.bottle_rebuild(formula("testball", url: "https://brew.sh/test-1.0.tar.gz"))).to eq(0)
  end

  it "uses the `:any` cellar for a relocatable bottle that needs relocation" do
    cmd = described_class.new(["testball"])
    expect(cmd.bottle_cellar(Utils::Bottles.tag, "local", relocatable: true, skip_relocation: false, padded: false))
      .to eq(:any)
  end

  it "keeps the default cellar for bottles with a padded prefix" do
    cmd = described_class.new(["testball"])
    tag = Utils::Bottles.tag
    expect(cmd.bottle_cellar(tag, "local", relocatable: false, skip_relocation: false, padded: true))
      .to eq(tag.default_cellar)
  end
end
