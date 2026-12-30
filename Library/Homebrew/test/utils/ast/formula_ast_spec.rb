# typed: true
# frozen_string_literal: true

require "utils/ast"

RSpec.describe Utils::AST::FormulaAST do
  subject(:formula_ast) do
    described_class.new <<~RUBY
      class Foo < Formula
        url "https://brew.sh/foo-1.0.tar.gz"
        license all_of: [
          :public_domain,
          "MIT",
          "GPL-3.0-or-later" => { with: "Autoconf-exception-3.0" },
        ]
      end
    RUBY
  end

  describe ".new" do
    it "finds the formula class after other top-level statements" do
      formula_ast = described_class.new <<~RUBY
        require "language/node"

        class Foo < Formula
          url "https://brew.sh/foo-1.0.tar.gz"
        end
      RUBY

      expect(formula_ast.children.map(&:source)).to eq(['url "https://brew.sh/foo-1.0.tar.gz"'])
    end

    it "prefers the class that inherits from `Formula` to other classes" do
      formula_ast = described_class.new <<~RUBY
        class FooDownloadStrategy < CurlDownloadStrategy
          def stage; end
        end

        class Foo < Formula
          url "https://brew.sh/foo-1.0.tar.gz"
        end
      RUBY

      expect(formula_ast.children.map(&:source)).to eq(['url "https://brew.sh/foo-1.0.tar.gz"'])
    end
  end

  describe "#test_commands" do
    it "extracts literal executables even when their arguments are interpolated" do
      ast = described_class.new <<~'RUBY'
        class Foo < Formula
          test do
            system "foo #{testpath}"
            system "foo#{suffix}"
            pipe_output "#{bin}/foo", "input"
            system bin/"foo"
            shell_output "#{bin}/foo " \
                         "--version"
            pipe_output "baz #{testpath} " \
                        "--verbose", "input"
          end
          on_linux do
            test { shell_output "bar" }
          end
        end
      RUBY
      expect(ast.test_commands).to eq([[:system, "foo"], [:pipe_output, "baz"], [:shell_output, "bar"]])
    end

    it "reads executable names across adjacent strings up to whitespace or interpolation" do
      ast = described_class.new <<~'RUBY'
        class Foo < Formula
          test do
            shell_output "foo" \
                         " --help"
            system "b" "ar"
            pipe_output "ba" "z #{argument}", "input"
            shell_output "qu" "x#{suffix} --help"
            system "#{bin}" "/tool --help"
          end
        end
      RUBY
      expect(ast.test_commands).to eq([[:shell_output, "foo"], [:system, "bar"], [:pipe_output, "baz"]])
    end

    it "finds conditional formula tests without including tests in other scopes" do
      ast = described_class.new <<~RUBY
        class Foo < Formula
          if OS.mac?
            test { system "foo" }
          end
          def install
            test { system "helper" }
          end
          resource "bar" do
            test { system "bar" }
          end
        end
      RUBY
      expect(ast.test_commands).to eq([[:system, "foo"]])
    end
  end

  describe ".valid_bump?" do
    let(:original) do
      <<~RUBY
        class Foo < Formula
          url "https://example.org/foo-1.tar.gz"
          sha256 "#{"a" * 64}"

          def install
            system "make", "install"
          end
        end
      RUBY
    end

    let(:updated) { original.sub("foo-1", "foo-2").sub("a" * 64, "b" * 64) }

    let(:with_pypi_resource) do
      resource = <<~RUBY
        resource "example" do
          url "https://files.pythonhosted.org/packages/example-1.0.tar.gz"
          sha256 "#{"c" * 64}"
        end
      RUBY
      original.sub("  def install", "#{resource.gsub(/^/, "  ")}\n  def install")
    end

    it "accepts release data and rejects changes to the installer or download host" do
      changes = [updated, updated.sub('"make"', '"cmake"'), updated.sub("example.org", "example.net")]
      expect(changes.map { |source| described_class.valid_bump?(original, source) }).to eq([true, false, false])
    end

    it "requires a strict version increase over the checkout" do
      base = original.sub("foo-1", "foo-3.0")
      expect(%w[2.0 3.0 4.0].map do |version|
        described_class.valid_bump?(base, base.sub("foo-3.0", "foo-#{version}"), version:)
      end).to eq([false, false, true])
    end

    it "generates the same GNU mirror for upper-case schemes" do
      expect(URL.automatic_mirror("HTTPS://ftp.gnu.org/gnu/foo-2.tar.gz"))
        .to eq("HTTPS://ftpmirror.gnu.org/foo-2.tar.gz")
    end

    it "allows FTP archive and automatic mirror updates only within the same origin" do
      base = original.sub("https://example.org", "ftp://ftp.gnu.org/gnu")
      release = base.sub("foo-1", "foo-2")
      mirrored = release.sub("  sha256", "  mirror \"ftp://ftpmirror.gnu.org/foo-2.tar.gz\"\n  sha256")
      proposals = [mirrored, release.sub("ftp://", "http://"), release.sub("ftp.gnu.org", "example.net"),
                   release.sub("ftp.gnu.org", "ftp.gnu.org:2121")]
      expect(proposals.map { |proposal| described_class.valid_bump?(base, proposal) })
        .to eq([true, false, false, false])
    end

    it "allows dropping stable mirrors and checks the origins of the remaining mirrors" do
      first = "  mirror \"https://one.example/foo-1.tar.gz\"\n"
      second = "  mirror \"https://two.example/foo-1.tar.gz\"\n"
      with_mirrors = original.sub("  sha256", "#{first}#{second}  sha256")
      retained = updated.sub("  sha256", "#{second.sub("foo-1", "foo-2")}  sha256")
      proposals = [updated, retained, retained.sub("two.example", "three.example")]
      expect(proposals.map { |source| described_class.valid_bump?(with_mirrors, source) }).to eq([true, true, false])
    end

    it "accepts only the automatic mirror for the new stable URL" do
      source = original.sub("example.org", "ftp.gnu.org/gnu")
      mirror = '  mirror "https://ftpmirror.gnu.org/foo-2.tar.gz"'
      with_mirror = source.sub("foo-1", "foo-2").sub("  sha256", "#{mirror}\n  sha256")
      proposals = [with_mirror, with_mirror.sub("ftpmirror.gnu.org", "example.net"),
                   with_mirror.sub("ftpmirror.gnu.org/foo-2", "ftpmirror.gnu.org/other-2"),
                   with_mirror.sub(mirror, "#{mirror}\n#{mirror}")]
      expect(proposals.map do |proposal|
        described_class.valid_bump?(source, proposal)
      end).to eq([true, false, false, false])
    end

    it "requires an unambiguous stable URL when adding an automatic mirror" do
      source = original.sub("  sha256", "  url \"https://example.net/foo-1.tar.gz\"\n  sha256")
                       .sub("example.org", "ftp.gnu.org/gnu")
      proposal = source.sub("  sha256", "  mirror \"https://ftpmirror.gnu.org/foo-1.tar.gz\"\n  sha256")
      expect(described_class.valid_bump?(source, proposal)).to be(false)
    end

    it "checks the stable version from an override, Git tag or archive URL" do
      url = 'url "https://example.org/foo-2.0.tar.gz"'
      releases = [url, "#{url}, tag: 'v3.0'", "#{url}, tag: 'v3.0'\nversion '4.0'"]
      versions = %w[2.0 3.0 4.0]
      expect(releases.map do |release|
        source = "class Foo < Formula\nstable do\n#{release}\nend\nend\n"
        versions.select { |version| described_class.valid_bump?(source.gsub(/[234]\.0/, "1.0"), source, version:) }
      end).to eq([["2.0"], ["3.0"], ["4.0"]])
    end

    it "declines a version it cannot establish from the stable declarations" do
      url = 'url "https://example.org/foo-2.0.tar.gz"'
      releases = ["#{url}, tag: RELEASE_TAG", "#{url}\non_macos do\nversion '2.0'\nend",
                  "#{url}\nother.stable do\nversion '2.0'\nend"]
      expect(releases.map do |release|
        source = "class Foo < Formula\n#{release}\nend\n"
        described_class.new(source).stable_version
      end).to all(be_nil)
    end

    it "ignores compiler versions in `fails_with` blocks" do
      fails_with = "fails_with :gcc do\nversion '12'\nend\n"
      releases = ["url 'https://example.org/foo-2.0.tar.gz'\n#{fails_with}",
                  "url 'https://example.org/foo.tar.gz'\nversion '2.0'\non_arm do\n#{fails_with}end\n"]
      expect(releases.map do |release|
        source = "class Foo < Formula\n#{release}end\n"
        described_class.valid_bump?(source.sub("2.0", "1.0"), source, version: "2.0")
      end).to all(be(true))
    end

    it "limits mirror removal to the stable download" do
      source = <<~RUBY
        class Foo < Formula
          stable do
            url "https://example.org/foo.tar.gz"
            mirror RELEASE_MIRROR
          end

          resource "bar" do
            url "https://example.org/bar.tar.gz"
            mirror "https://mirror.example/bar.tar.gz"
          end
        end
      RUBY
      without_stable = source.lines.reject { |line| line.include?("RELEASE_MIRROR") }.join
      without_both = without_stable.lines.reject { |line| line.strip.start_with?("mirror ") }.join
      expect([without_stable, without_both].map { |proposal| described_class.valid_bump?(source, proposal) })
        .to eq([true, false])
    end

    it "accepts a new PyPI resource containing only a source and checksum" do
      expect(described_class.valid_bump?(original, with_pypi_resource.sub("foo-1", "foo-2"))).to be(true)
    end

    it "accepts regenerated PyPI resources with an optional literal version" do
      base = with_pypi_resource
      proposed = base.sub("foo-1", "foo-2").sub("example-1.0", "example-2.0").sub("c" * 64, "d" * 64)
      declarations = [base.sub("    sha256", "    version '1.0'\n    sha256"),
                      base.sub("  end", "    version \"1.0\"\n  end"),
                      base.sub("  end", "    version(\"1.0\")\n  end"),
                      base.sub("  end", "    version release_version\n  end"),
                      base.sub("  end", "    version \"1.0\"\n    patch :DATA\n  end"),
                      base.sub("  end", "    version \"1.0\"; patch :DATA\n  end")]
      expect(declarations.map { |source| described_class.valid_bump?(source, proposed, version: "2") })
        .to eq([true, true, true, false, false, false])
    end
  end

  describe "#remove_patches" do
    let(:patch) do
      <<~RUBY.chomp
        patch do
          url "https://github.com/example/project/commit/#{"a" * 40}.patch"
          sha256 "#{"b" * 64}"
        end
      RUBY
    end

    it "preserves surrounding comments and removes only the selected HEAD patch" do
      modified_patch = patch.sub("a" * 40, "c" * 40)
      ast = described_class.new("class Foo < Formula\n# Keep this explanation\n" \
                                "#{patch}\nhead do\n#{modified_patch}\nend\nend\n")
      ast.remove_patches do |node|
        [node].select { |patch_node| patch_node.source&.include?("https://github.com/example/project/commit/#{"c" * 40}.patch") }
      end

      expect(ast.process).to eq("class Foo < Formula\n# Keep this explanation\n#{patch}\nhead do\nend\nend\n")
    end

    it "removes empty platform wrappers including comments inside removed patches" do
      ast = described_class.new("class Foo < Formula\n# Patches\non_macos do\n# Platform explanation\non_arm do\n" \
                                "#{patch.sub("patch do", "patch do\n# Patch-specific explanation")}\nend\nend\nend\n")
      ast.remove_patches { |node| [node] }

      expect(ast.process).to eq("class Foo < Formula\nend\n")
    end

    it "removes adjoining comments and redundant blank lines for adjacent and separated patches" do
      ast = described_class.new <<~RUBY
        class Foo < Formula
          # Keep the dependency explanation.
          depends_on "foo" # Keep the inline comment.

          # Backport a build fix.
          # These commits will be included in the next release.
          patch do
            url "https://example.com/first.patch"
          end
          patch do
            url "https://example.com/second.patch"
          end

          # Backport another fix.
          patch do
            url "https://example.com/third.patch"
          end

          # Keep the installation explanation.
          def install
            bin.install "foo"
          end
        end
      RUBY
      ast.remove_patches { |node| [node] }

      expect(ast.process).to eq <<~RUBY
        class Foo < Formula
          # Keep the dependency explanation.
          depends_on "foo" # Keep the inline comment.

          # Keep the installation explanation.
          def install
            bin.install "foo"
          end
        end
      RUBY
    end

    it "preserves general comments separated from a patch comment by a blank line" do
      ast = described_class.new <<~RUBY
        class Foo < Formula
          # These build notes also apply without the patch.
          # Keep them when updating the formula.

          # Backport a build fix.
          patch do
            url "https://example.com/fix.patch"
          end

          def install
            bin.install "foo"
          end
        end
      RUBY
      ast.remove_patches { |node| [node] }

      expect(ast.process).to eq <<~RUBY
        class Foo < Formula
          # These build notes also apply without the patch.
          # Keep them when updating the formula.

          def install
            bin.install "foo"
          end
        end
      RUBY
    end

    it "preserves an adjoining dependency's inline comment and a retained patch's comment" do
      ast = described_class.new <<~RUBY
        class Foo < Formula
          depends_on "foo" # The system library is too old.
          # Backport a build fix.
          patch do
            url "https://example.com/first.patch"
          end
          # This other fix is still needed.
          patch do
            url "https://example.com/second.patch"
          end
        end
      RUBY
      ast.remove_patches { |node| node.source&.include?("first.patch") ? [node] : [] }

      expect(ast.process).to eq <<~RUBY
        class Foo < Formula
          depends_on "foo" # The system library is too old.
          # This other fix is still needed.
          patch do
            url "https://example.com/second.patch"
          end
        end
      RUBY
    end

    it "preserves a platform wrapper containing other declarations" do
      ast = described_class.new("class Foo < Formula\non_macos do\n# Keep\ndepends_on 'foo'\n#{patch}\nend\nend\n")
      ast.remove_patches { |node| [node] }

      expect(ast.process).to eq("class Foo < Formula\non_macos do\n# Keep\ndepends_on 'foo'\nend\nend\n")
    end
  end

  describe "#patches_for_removal" do
    it "keeps a patch that contains more than declarations" do
      formula = <<~RUBY
        class Foo < Formula
          patch do
            url "https://example.com/fix.patch"
            sha256 "#{"b" * 64}" if OS.mac?
          end
        end
      RUBY
      ast = described_class.new(formula)

      ast.remove_patches { |node| ast.patches_for_removal(node) { true } }

      expect(ast.process).to eq(formula)
    end
  end

  describe "#resource" do
    it "finds resource block in a formula" do
      formula_ast = described_class.new <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tar.gz"

          resource "foo" do
            url "https://brew.sh/foo-1.0.tar.gz"
          end
        end
      RUBY

      expect(formula_ast.resource("foo").children[2].children[2].value).to eq("https://brew.sh/foo-1.0.tar.gz")
    end

    it "finds resource in `stable` block" do
      formula_ast = described_class.new <<~RUBY
        class Foo < Formula
          stable do
            url "https://brew.sh/foo-1.0.tar.gz"

            resource "foo" do
              url "https://brew.sh/foo-1.1.tar.gz"
            end
          end

          resource "foo" do
            url "https://brew.sh/foo-1.0.tar.gz"
          end
        end
      RUBY

      expect(formula_ast.resource("foo").children[2].children[2].value).to eq("https://brew.sh/foo-1.1.tar.gz")
    end

    it "raises an exception when resource block does not exist" do
      formula_ast = described_class.new <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tar.gz"
        end
      RUBY

      expect { formula_ast.resource("foo") }.to raise_error("Could not find resource 'foo' block!")
    end
  end

  describe "#replace_stanza" do
    it "replaces the specified stanza in a formula" do
      formula_ast.replace_stanza(:license, :public_domain)
      expect(formula_ast.process).to eq <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tar.gz"
          license :public_domain
        end
      RUBY
    end
  end

  describe "#add_stanza" do
    it "adds the specified stanza to a formula" do
      formula_ast.add_stanza(:revision, 1)
      expect(formula_ast.process).to eq <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tar.gz"
          license all_of: [
            :public_domain,
            "MIT",
            "GPL-3.0-or-later" => { with: "Autoconf-exception-3.0" },
          ]
          revision 1
        end
      RUBY
    end

    it "adds a stanza without a defined position before the first unrecognised component" do
      formula_ast = described_class.new <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tar.gz"
          license :mit
          unrecognised "a"
        end
      RUBY

      formula_ast.add_stanza(:undefined, "b")

      expect(formula_ast.process).to eq <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tar.gz"
          license :mit
          undefined "b"
          unrecognised "a"
        end
      RUBY
    end
  end

  describe "#replace_stable_stanza_value" do
    it "replaces a stable stanza argument" do
      formula_ast.replace_stable_stanza_value(:url, "https://brew.sh/foo-2.0.tar.gz")

      expect(formula_ast.process).to eq <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-2.0.tar.gz"
          license all_of: [
            :public_domain,
            "MIT",
            "GPL-3.0-or-later" => { with: "Autoconf-exception-3.0" },
          ]
        end
      RUBY
    end
  end

  describe "#replace_stable_stanza_hash_value" do
    subject(:formula_ast) do
      described_class.new <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo.git",
              tag:      "v1.0",
              revision: "abc123"
        end
      RUBY
    end

    it "replaces a stable stanza keyword value" do
      formula_ast.replace_stable_stanza_hash_value(:url, :tag, "v2.0")
      formula_ast.replace_stable_stanza_hash_value(:url, :revision, "def456")

      expect(formula_ast.process).to eq <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo.git",
              tag:      "v2.0",
              revision: "def456"
        end
      RUBY
    end
  end

  describe "#add_stanzas_after" do
    it "adds multiple stanzas after the specified stanza" do
      formula_ast.add_stanzas_after(:url, [[:mirror, "https://example.com/foo-1.0.tar.gz"], [:version, "1.0"]])

      expect(formula_ast.process).to eq <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tar.gz"
          mirror "https://example.com/foo-1.0.tar.gz"
          version "1.0"
          license all_of: [
            :public_domain,
            "MIT",
            "GPL-3.0-or-later" => { with: "Autoconf-exception-3.0" },
          ]
        end
      RUBY
    end

    it "adds stanzas after comments following a multi-line stanza" do
      formula_ast = described_class.new <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo.git",
              tag:      "v1.0",
              revision: "abc"
          # keep with url
          license :mit
        end
      RUBY

      formula_ast.add_stanzas_after(:url, [[:version, "1.0"]])

      expect(formula_ast.process).to eq <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo.git",
              tag:      "v1.0",
              revision: "abc"
          # keep with url
          version "1.0"
          license :mit
        end
      RUBY
    end

    it "adds stanzas after a comment on the same line as the stanza" do
      formula_ast = described_class.new <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tar.gz" # keep with url
          license :mit
        end
      RUBY

      formula_ast.add_stanzas_after(:url, [[:version, "1.0"]])

      expect(formula_ast.process).to eq <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tar.gz" # keep with url
          version "1.0"
          license :mit
        end
      RUBY
    end
  end

  describe "#remove_stable_stanza" do
    it "removes the stable stanza" do
      formula_ast = described_class.new <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tar.gz"
          version "1.0"
          license :mit
        end
      RUBY

      formula_ast.remove_stable_stanza(:version)

      expect(formula_ast.process).to eq <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tar.gz"
          license :mit
        end
      RUBY
    end
  end

  describe "#add_stable_stanzas_after" do
    it "adds stanzas inside the `stable` block" do
      formula_ast = described_class.new <<~RUBY
        class Foo < Formula
          stable do
            url "https://brew.sh/foo-1.0.tar.gz"
            sha256 "#{"a" * 64}"
          end
        end
      RUBY

      formula_ast.add_stable_stanzas_after(:url, [[:version, "1.0"]])

      expect(formula_ast.process).to eq <<~RUBY
        class Foo < Formula
          stable do
            url "https://brew.sh/foo-1.0.tar.gz"
            version "1.0"
            sha256 "#{"a" * 64}"
          end
        end
      RUBY
    end
  end

  describe "#replace_resource_stanza_value" do
    subject(:formula_ast) do
      described_class.new <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tar.gz"

          resource "bar" do
            url "https://brew.sh/bar-1.0.tar.gz"
            mirror "https://example.com/bar-1.0.tar.gz"
            sha256 "#{"e" * 64}"
          end
        end
      RUBY
    end

    it "replaces resource stanza arguments" do
      formula_ast.replace_resource_stanza_value("bar", :url, "https://brew.sh/bar-2.0.tar.gz")
      formula_ast.replace_resource_stanza_value("bar", :mirror, "https://example.com/bar-2.0.tar.gz")
      formula_ast.replace_resource_stanza_value("bar", :sha256, "f" * 64)
      formula_ast.add_stanzas_after(:sha256, [[:version, "2.0"]], parent: formula_ast.resource("bar"))

      expect(formula_ast.process).to eq <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tar.gz"

          resource "bar" do
            url "https://brew.sh/bar-2.0.tar.gz"
            mirror "https://example.com/bar-2.0.tar.gz"
            sha256 "#{"f" * 64}"
            version "2.0"
          end
        end
      RUBY
    end
  end

  describe "#replace_resource_stanza_hash_value" do
    subject(:formula_ast) do
      described_class.new <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tar.gz"

          resource "bar" do
            url "https://brew.sh/bar.git",
                tag:      "v1.0",
                revision: "#{"a" * 40}"
          end
        end
      RUBY
    end

    it "replaces keyword arguments of a resource stanza" do
      formula_ast.replace_resource_stanza_hash_value("bar", :url, :tag, "v2.0")
      formula_ast.replace_resource_stanza_hash_value("bar", :url, :revision, "b" * 40)

      expect(formula_ast.process).to eq <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tar.gz"

          resource "bar" do
            url "https://brew.sh/bar.git",
                tag:      "v2.0",
                revision: "#{"b" * 40}"
          end
        end
      RUBY
    end

    it "raises when the keyword is missing" do
      expect { formula_ast.replace_resource_stanza_hash_value("bar", :url, :branch, "main") }
        .to raise_error(/Could not find 'branch' value/)
    end
  end

  describe "#replace_resource_stanzas" do
    it "inserts resource stanzas before the install method" do
      formula_ast = described_class.new <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tar.gz"

          def install
            bin.install "foo"
          end
        end
      RUBY

      formula_ast.replace_resource_stanzas <<~RUBY
        resource "bar" do
          url "https://brew.sh/bar-1.0.tar.gz"
          sha256 "#{"e" * 64}"
        end

      RUBY

      expect(formula_ast.process).to eq <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tar.gz"

          resource "bar" do
            url "https://brew.sh/bar-1.0.tar.gz"
            sha256 "#{"e" * 64}"
          end

          def install
            bin.install "foo"
          end
        end
      RUBY
    end

    context "when resource stanzas already exist" do
      subject(:formula_ast) do
        described_class.new <<~RUBY
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"

            # RESOURCE-ERROR: Unable to resolve "baz"
            resource "bar" do
              url "https://brew.sh/bar-1.0.tar.gz"
              sha256 "#{"e" * 64}"
            end

            def install
              bin.install "foo"
            end
          end
        RUBY
      end

      it "replaces the existing resource stanza group" do
        formula_ast.replace_resource_stanzas <<~RUBY
          resource "baz" do
            url "https://brew.sh/baz-1.0.tar.gz"
            sha256 "#{"f" * 64}"
          end

        RUBY

        expect(formula_ast.process).to eq <<~RUBY
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"

            resource "baz" do
              url "https://brew.sh/baz-1.0.tar.gz"
              sha256 "#{"f" * 64}"
            end

            def install
              bin.install "foo"
            end
          end
        RUBY
      end
    end

    context "when resource stanzas are split into multiple groups" do
      subject(:formula_ast) do
        described_class.new <<~RUBY
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"

            resource "bar" do
              url "https://brew.sh/bar-1.0.tar.gz"
              sha256 "#{"e" * 64}"
            end

            depends_on "pkg-config" => :build

            resource "baz" do
              url "https://brew.sh/baz-1.0.tar.gz"
              sha256 "#{"f" * 64}"
            end
          end
        RUBY
      end

      it "returns :multiple_groups" do
        expect(formula_ast.replace_resource_stanzas("")).to be(:multiple_groups)
      end
    end
  end

  describe "#remove_stanza" do
    context "when stanza to be removed is a single line followed by a blank line" do
      subject(:formula_ast) do
        described_class.new <<~RUBY.chomp
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"
            license :cannot_represent

            bottle do
              sha256 "f7b1fc772c79c20fddf621ccc791090bc1085fcef4da6cca03399424c66e06ca" => :sonoma
            end
          end
        RUBY
      end

      let(:new_contents) do
        <<~RUBY.chomp
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"

            bottle do
              sha256 "f7b1fc772c79c20fddf621ccc791090bc1085fcef4da6cca03399424c66e06ca" => :sonoma
            end
          end
        RUBY
      end

      it "removes the line containing the stanza" do
        formula_ast.remove_stanza(:license)
        expect(formula_ast.process).to eq(new_contents)
      end
    end

    context "when stanza to be removed is a multiline block followed by a blank line" do
      subject(:formula_ast) do
        described_class.new <<~RUBY.chomp
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"
            license all_of: [
              :public_domain,
              "MIT",
              "GPL-3.0-or-later" => { with: "Autoconf-exception-3.0" },
            ]

            bottle do
              sha256 "f7b1fc772c79c20fddf621ccc791090bc1085fcef4da6cca03399424c66e06ca" => :sonoma
            end
          end
        RUBY
      end

      let(:new_contents) do
        <<~RUBY.chomp
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"

            bottle do
              sha256 "f7b1fc772c79c20fddf621ccc791090bc1085fcef4da6cca03399424c66e06ca" => :sonoma
            end
          end
        RUBY
      end

      it "removes the lines containing the stanza" do
        formula_ast.remove_stanza(:license)
        expect(formula_ast.process).to eq(new_contents)
      end
    end

    context "when stanza to be removed has a comment on the same line" do
      subject(:formula_ast) do
        described_class.new <<~RUBY.chomp
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"
            license :cannot_represent # comment

            bottle do
              sha256 "f7b1fc772c79c20fddf621ccc791090bc1085fcef4da6cca03399424c66e06ca" => :sonoma
            end
          end
        RUBY
      end

      let(:new_contents) do
        <<~RUBY.chomp
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"
             # comment

            bottle do
              sha256 "f7b1fc772c79c20fddf621ccc791090bc1085fcef4da6cca03399424c66e06ca" => :sonoma
            end
          end
        RUBY
      end

      it "removes the stanza but keeps the comment and its whitespace" do
        formula_ast.remove_stanza(:license)
        expect(formula_ast.process).to eq(new_contents)
      end
    end

    context "when stanza to be removed has a comment on the next line" do
      subject(:formula_ast) do
        described_class.new <<~RUBY.chomp
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"
            license :cannot_represent
            # comment

            bottle do
              sha256 "f7b1fc772c79c20fddf621ccc791090bc1085fcef4da6cca03399424c66e06ca" => :sonoma
            end
          end
        RUBY
      end

      let(:new_contents) do
        <<~RUBY.chomp
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"
            # comment

            bottle do
              sha256 "f7b1fc772c79c20fddf621ccc791090bc1085fcef4da6cca03399424c66e06ca" => :sonoma
            end
          end
        RUBY
      end

      it "removes the stanza but keeps the comment" do
        formula_ast.remove_stanza(:license)
        expect(formula_ast.process).to eq(new_contents)
      end
    end

    context "when stanza to be removed has newlines before and after" do
      subject(:formula_ast) do
        described_class.new <<~RUBY.chomp
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"

            bottle do
              sha256 "f7b1fc772c79c20fddf621ccc791090bc1085fcef4da6cca03399424c66e06ca" => :sonoma
            end

            head do
              url "https://brew.sh/foo.git", branch: "develop"
            end
          end
        RUBY
      end

      let(:new_contents) do
        <<~RUBY.chomp
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"

            head do
              url "https://brew.sh/foo.git", branch: "develop"
            end
          end
        RUBY
      end

      it "removes the stanza and preceding newline" do
        formula_ast.remove_stanza(:bottle)
        expect(formula_ast.process).to eq(new_contents)
      end
    end

    context "when stanza to be removed is at the end of the formula" do
      subject(:formula_ast) do
        described_class.new <<~RUBY.chomp
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"
            license :cannot_represent

            bottle do
              sha256 "f7b1fc772c79c20fddf621ccc791090bc1085fcef4da6cca03399424c66e06ca" => :sonoma
            end
          end
        RUBY
      end

      let(:new_contents) do
        <<~RUBY.chomp
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"
            license :cannot_represent
          end
        RUBY
      end

      it "removes the stanza and preceding newline" do
        formula_ast.remove_stanza(:bottle)
        expect(formula_ast.process).to eq(new_contents)
      end
    end
  end

  describe "#add_bottle_block" do
    let(:bottle_output) do
      <<-RUBY
  bottle do
    sha256 "f7b1fc772c79c20fddf621ccc791090bc1085fcef4da6cca03399424c66e06ca" => :sonoma
  end
      RUBY
    end

    context "when `license` is a string" do
      subject(:formula_ast) do
        described_class.new <<~RUBY.chomp
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"
            license "MIT"
          end
        RUBY
      end

      let(:new_contents) do
        <<~RUBY.chomp
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"
            license "MIT"

            bottle do
              sha256 "f7b1fc772c79c20fddf621ccc791090bc1085fcef4da6cca03399424c66e06ca" => :sonoma
            end
          end
        RUBY
      end

      it "adds `bottle` after `license`" do
        formula_ast.add_bottle_block(bottle_output)
        expect(formula_ast.process).to eq(new_contents)
      end
    end

    context "when `license` is a symbol" do
      subject(:formula_ast) do
        described_class.new <<~RUBY.chomp
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"
            license :cannot_represent
          end
        RUBY
      end

      let(:new_contents) do
        <<~RUBY.chomp
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"
            license :cannot_represent

            bottle do
              sha256 "f7b1fc772c79c20fddf621ccc791090bc1085fcef4da6cca03399424c66e06ca" => :sonoma
            end
          end
        RUBY
      end

      it "adds `bottle` after `license`" do
        formula_ast.add_bottle_block(bottle_output)
        expect(formula_ast.process).to eq(new_contents)
      end
    end

    context "when `license` is multiline" do
      subject(:formula_ast) do
        described_class.new <<~RUBY.chomp
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"
            license all_of: [
              :public_domain,
              "MIT",
              "GPL-3.0-or-later" => { with: "Autoconf-exception-3.0" },
            ]
          end
        RUBY
      end

      let(:new_contents) do
        <<~RUBY.chomp
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"
            license all_of: [
              :public_domain,
              "MIT",
              "GPL-3.0-or-later" => { with: "Autoconf-exception-3.0" },
            ]

            bottle do
              sha256 "f7b1fc772c79c20fddf621ccc791090bc1085fcef4da6cca03399424c66e06ca" => :sonoma
            end
          end
        RUBY
      end

      it "adds `bottle` after `license`" do
        formula_ast.add_bottle_block(bottle_output)
        expect(formula_ast.process).to eq(new_contents)
      end
    end

    context "when `head` is a string" do
      subject(:formula_ast) do
        described_class.new <<~RUBY.chomp
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"
            head "https://brew.sh/foo.git", branch: "develop"
          end
        RUBY
      end

      let(:new_contents) do
        <<~RUBY.chomp
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"
            head "https://brew.sh/foo.git", branch: "develop"

            bottle do
              sha256 "f7b1fc772c79c20fddf621ccc791090bc1085fcef4da6cca03399424c66e06ca" => :sonoma
            end
          end
        RUBY
      end

      it "adds `bottle` after `head`" do
        formula_ast.add_bottle_block(bottle_output)
        expect(formula_ast.process).to eq(new_contents)
      end
    end

    context "when `head` is a block" do
      subject(:formula_ast) do
        described_class.new <<~RUBY.chomp
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"

            head do
              url "https://brew.sh/foo.git", branch: "develop"
            end
          end
        RUBY
      end

      let(:new_contents) do
        <<~RUBY.chomp
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"

            bottle do
              sha256 "f7b1fc772c79c20fddf621ccc791090bc1085fcef4da6cca03399424c66e06ca" => :sonoma
            end

            head do
              url "https://brew.sh/foo.git", branch: "develop"
            end
          end
        RUBY
      end

      it "adds `bottle` before `head`" do
        formula_ast.add_bottle_block(bottle_output)
        expect(formula_ast.process).to eq(new_contents)
      end
    end

    context "when there is a comment on the same line" do
      subject(:formula_ast) do
        described_class.new <<~RUBY.chomp
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz" # comment
          end
        RUBY
      end

      let(:new_contents) do
        <<~RUBY.chomp
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz" # comment

            bottle do
              sha256 "f7b1fc772c79c20fddf621ccc791090bc1085fcef4da6cca03399424c66e06ca" => :sonoma
            end
          end
        RUBY
      end

      it "adds `bottle` after the comment" do
        formula_ast.add_bottle_block(bottle_output)
        expect(formula_ast.process).to eq(new_contents)
      end
    end

    context "when the next line is a comment" do
      subject(:formula_ast) do
        described_class.new <<~RUBY.chomp
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"
            # comment
          end
        RUBY
      end

      let(:new_contents) do
        <<~RUBY.chomp
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"
            # comment

            bottle do
              sha256 "f7b1fc772c79c20fddf621ccc791090bc1085fcef4da6cca03399424c66e06ca" => :sonoma
            end
          end
        RUBY
      end

      it "adds `bottle` after the comment" do
        formula_ast.add_bottle_block(bottle_output)
        expect(formula_ast.process).to eq(new_contents)
      end
    end

    context "when the next line is blank and the one after it is a comment" do
      subject(:formula_ast) do
        described_class.new <<~RUBY.chomp
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"

            # comment
          end
        RUBY
      end

      let(:new_contents) do
        <<~RUBY.chomp
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tar.gz"

            bottle do
              sha256 "f7b1fc772c79c20fddf621ccc791090bc1085fcef4da6cca03399424c66e06ca" => :sonoma
            end

            # comment
          end
        RUBY
      end

      it "adds `bottle` before the comment" do
        formula_ast.add_bottle_block(bottle_output)
        expect(formula_ast.process).to eq(new_contents)
      end
    end
  end
end
