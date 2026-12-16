# typed: strict
# frozen_string_literal: true

module Test
  module Helper
    module IntegrationTest
      sig {
        params(
          name:           String,
          content:        T.nilable(String),
          tap:            Tap,
          bottle_block:   T.nilable(String),
          tab_attributes: T.nilable(T::Hash[T.untyped, T.untyped]),
        ).returns(Pathname)
      }
      def setup_test_formula(name, content = nil, tap: CoreTap.instance,
                             bottle_block: nil, tab_attributes: nil)
        case name
        when /^testball/
          # Use a different tarball for testball2 to avoid lock errors when writing concurrency tests
          prefix = if name == "testball2"
            "testball2"
          else
            "testball"
          end
          tarball = if OS.linux?
            TEST_FIXTURE_DIR/"tarballs/#{prefix}-0.1-linux.tbz"
          else
            TEST_FIXTURE_DIR/"tarballs/#{prefix}-0.1.tbz"
          end
          bottle_block ||= <<~RUBY if name == "testball_bottle"
            bottle do
              root_url "file://#{TEST_FIXTURE_DIR}/bottles"
              sha256 cellar: :any_skip_relocation, all: "d7b9f4e8bf83608b71fe958a99f19f2e5e68bb2582965d32e41759c24f1aef97"
            end
          RUBY
          content = <<~RUBY
            desc "Some test"
            homepage "https://brew.sh/#{name}"
            url "file://#{tarball}"
            sha256 "#{tarball.sha256}"

            option "with-foo", "Build with foo"
            #{bottle_block}
            def install
              (prefix/"foo"/"test").write("test") if build.with? "foo"
              prefix.install Dir["*"]
              (buildpath/"test.c").write \
                "#include <stdio.h>\\nint main(){printf(\\"test\\");return 0;}"
              bin.mkpath
              system ENV.cc, "test.c", "-o", bin/"test"
            end

            #{content}

            # something here
          RUBY
        when "bar"
          content = <<~RUBY
            url "https://brew.sh/#{name}-1.0"
            depends_on "foo"
          RUBY
        when "package_license"
          content = <<~RUBY
            url "https://brew.sh/#patchelf-1.0"
            license "0BSD"
          RUBY
        else
          content ||= <<~RUBY
            url "https://brew.sh/#{name}-1.0"
          RUBY
        end

        formula_path = tap.new_formula_path(name.downcase).tap do |path|
          path.dirname.mkpath
          path.write <<~RUBY
            class #{Formulary.class_s(name)} < Formula
            #{content.gsub(/^(?!$)/, "  ")}
            end
          RUBY

          tap.clear_cache
        end

        return formula_path if tab_attributes.nil?

        formula = ::Formula[name]
        keg = formula.prefix
        keg.mkpath

        tab = Tab.create(formula)
        tab_attributes.each do |key, value|
          tab.public_send(:"#{key}=", value)
        end
        tab.write

        formula_path
      end

      sig { params(name: String, content: T.nilable(String), build_bottle: T::Boolean).void }
      def install_test_formula(name, content = nil, build_bottle: false)
        setup_test_formula(name, content)
        fi = FormulaInstaller.new(::Formula[name], build_bottle:, installed_on_request: true)
        fi.prelude_fetch
        fi.prelude
        fi.fetch
        fi.install
        fi.finish
      end

      sig { params(name: String).void }
      def uninstall_test_formula(name)
        rack = HOMEBREW_CELLAR/name
        return unless rack.directory?

        kegs = rack.children.map { |prefix| Keg.new(prefix) }
        Homebrew::Uninstall.uninstall_kegs({ rack => kegs }, force: true, ignore_dependencies: true)
      end

      sig { returns(Pathname) }
      def setup_test_tap
        path = HOMEBREW_TAP_DIRECTORY/"homebrew/homebrew-foo"
        path.mkpath
        path.cd do
          system "git", "init"
          system "git", "remote", "add", "origin", "https://github.com/Homebrew/homebrew-foo"
          FileUtils.touch "readme"
          system "git", "add", "--all"
          system "git", "commit", "-m", "init"
        end
        path
      end

      sig { returns(String) }
      def testball
        "#{TEST_FIXTURE_DIR}/testball.rb"
      end
    end
  end
end
