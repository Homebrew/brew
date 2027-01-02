# typed: true
# frozen_string_literal: true

require "livecheck/livecheck"
require "livecheck/skip_conditions"

RSpec.describe Homebrew::Livecheck::SkipConditions do
  sig { returns(T.class_of(Homebrew::Livecheck::SkipConditions)) }
  subject(:skip_conditions) { described_class }

  let(:formulae) do
    {
      basic:                   formula("test") do
        T.bind(self, T.class_of(Formula))
        desc "Test formula"
        homepage "https://brew.sh"
        url "https://brew.sh/test-0.0.1.tgz"
        head "https://github.com/Homebrew/brew.git", branch: "main"

        livecheck do
          url "https://formulae.brew.sh/api/formula/ruby.json"
          regex(/"stable":"(\d+(?:\.\d+)+)"/i)
        end
      end,
      deprecated:              formula("test_deprecated") do
        T.bind(self, T.class_of(Formula))
        desc "Deprecated test formula"
        homepage "https://brew.sh"
        url "https://brew.sh/test-0.0.1.tgz"
        deprecate! date: "2020-06-25", because: :unmaintained
      end,
      disabled:                formula("test_disabled") do
        T.bind(self, T.class_of(Formula))
        desc "Disabled test formula"
        homepage "https://brew.sh"
        url "https://brew.sh/test-0.0.1.tgz"
        disable! date: "2020-06-25", because: :unmaintained
      end,
      partially_disabled_arch: lambda do
        path = mktmpdir/"test_partially_disabled_arch.rb"
        architecture = Hardware::CPU.arm? ? "arm" : "intel"
        path.write <<~RUBY
          class TestPartiallyDisabledArch < Formula
            desc "Partially disabled (arch) test formula"
            homepage "https://brew.sh"
            url "https://brew.sh/test-0.0.1.tgz"
            on_#{architecture} do
              disable! date: "2020-06-25", because: :unmaintained
            end
          end
        RUBY

        Formulary.from_path(path)
      end.call,
      partially_disabled_os:   lambda do
        path = mktmpdir/"test_partially_disabled_os.rb"
        system = OS.mac? ? "macos" : "linux"
        path.write <<~RUBY
          class TestPartiallyDisabledOs < Formula
            desc "Partially disabled (OS) test formula"
            homepage "https://brew.sh"
            url "https://brew.sh/test-0.0.1.tgz"
            on_#{system} do
              disable! date: "2020-06-25", because: :unmaintained
            end
          end
        RUBY

        Formulary.from_path(path)
      end.call,
      head_only:               formula("test_head_only") do
        T.bind(self, T.class_of(Formula))
        desc "HEAD-only test formula"
        homepage "https://brew.sh"
        head "https://github.com/Homebrew/brew.git", branch: "main"
      end,
      gist:                    formula("test_gist") do
        T.bind(self, T.class_of(Formula))
        desc "Gist test formula"
        homepage "https://brew.sh"
        url "https://gist.github.com/Homebrew/0000000000"
      end,
      google_code_archive:     formula("test_google_code_archive") do
        T.bind(self, T.class_of(Formula))
        desc "Google Code Archive test formula"
        homepage "https://brew.sh"
        url "https://storage.googleapis.com/google-code-archive-downloads/v2/code.google.com/brew/brew-1.0.0.tar.gz"
      end,
      internet_archive:        formula("test_internet_archive") do
        T.bind(self, T.class_of(Formula))
        desc "Internet Archive test formula"
        homepage "https://brew.sh"
        url "https://web.archive.org/web/20200101000000/https://brew.sh/test-0.0.1.tgz"
      end,
      skip:                    formula("test_skip") do
        T.bind(self, T.class_of(Formula))
        desc "Skipped test formula"
        homepage "https://brew.sh"
        url "https://brew.sh/test-0.0.1.tgz"

        livecheck do
          skip
        end
      end,
      skip_with_message:       formula("test_skip_with_message") do
        T.bind(self, T.class_of(Formula))
        desc "Skipped test formula"
        homepage "https://brew.sh"
        url "https://brew.sh/test-0.0.1.tgz"

        livecheck do
          skip "Not maintained"
        end
      end,
      versioned:               formula("test@0.0.1") do
        T.bind(self, T.class_of(Formula))
        desc "Versioned test formula"
        homepage "https://brew.sh"
        url "https://brew.sh/test-0.0.1.tgz"
      end,
    }
  end
  let(:casks) do
    architecture = Hardware::CPU.arm? ? "arm" : "intel"
    system = OS.mac? ? "macos" : "linux"
    {
      basic:                                 Cask::Cask.new("test") do
        version "0.0.1,2"

        url "https://brew.sh/test-0.0.1.tgz"
        name "Test"
        desc "Test cask"
        homepage "https://brew.sh"

        livecheck do
          url "https://formulae.brew.sh/api/formula/ruby.json"
          regex(/"stable":"(\d+(?:\.\d+)+)"/i)
        end
      end,
      deprecated:                            Cask::Cask.new("test_deprecated") do
        version "0.0.1"
        sha256 :no_check

        url "https://brew.sh/test-#{version}.tgz"
        name "Test Deprecate"
        desc "Deprecated test cask"
        homepage "https://brew.sh"

        deprecate! date: "2020-06-25", because: :discontinued
      end,
      disabled:                              Cask::Cask.new("test_disabled") do
        version "0.0.1"
        sha256 :no_check

        url "https://brew.sh/test-#{version}.tgz"
        name "Test Disable"
        desc "Disabled test cask"
        homepage "https://brew.sh"

        disable! date: "2020-06-25", because: :discontinued
      end,
      partially_disabled_arch:               Cask::CaskLoader.from_content(<<~RUBY),
        cask "test_partially_disabled_arch" do
          version "0.0.1"
          sha256 :no_check

          url "https://brew.sh/test-0.0.1.tgz"
          name "Test Partially Disable Arch"
          desc "Partially disabled (arch) test cask"
          homepage "https://brew.sh"

          on_#{architecture} do
            disable! date: "2020-06-25", because: :unmaintained
          end
        end
      RUBY
      partially_disabled_os:                 Cask::CaskLoader.from_content(<<~RUBY),
        cask "test_partially_disabled_os" do
          version "0.0.1"
          sha256 :no_check

          url "https://brew.sh/test-0.0.1.tgz"
          name "Test Partially Disable OS"
          desc "Partially disabled (OS) test cask"
          homepage "https://brew.sh"

          on_#{system} do
            disable! date: "2020-06-25", because: :unmaintained
          end
        end
      RUBY
      future_disable_fails_gatekeeper_check: Cask::Cask.new("test_future_disable_fails_gatekeeper_check") do
        version "0.0.1"

        url "https://brew.sh/test-#{version}.tgz"
        name "Test Future Disabled Fails Gatekeeper Check"
        desc "Future Disable Fails Gatekeeper Check test cask"
        homepage "https://brew.sh"

        disable! date: "3000-06-25", because: :fails_gatekeeper_check
      end,
      extract_plist:                         Cask::Cask.new("test_extract_plist_skip") do
        version "0.0.1"

        url "https://brew.sh/test-#{version}.tgz"
        name "Test ExtractPlist Skip"
        desc "Skipped test cask"
        homepage "https://brew.sh"

        livecheck do
          strategy :extract_plist
        end
      end,
      latest:                                Cask::Cask.new("test_latest") do
        version :latest
        sha256 :no_check

        url "https://brew.sh/test-0.0.1.tgz"
        name "Test Latest"
        desc "Latest test cask"
        homepage "https://brew.sh"
      end,
      unversioned:                           Cask::Cask.new("test_unversioned") do
        version "1.2.3"
        sha256 :no_check

        url "https://brew.sh/test.tgz"
        name "Test Unversioned"
        desc "Unversioned test cask"
        homepage "https://brew.sh"
      end,
      skip:                                  Cask::Cask.new("test_skip") do
        version "0.0.1"

        url "https://brew.sh/test-#{version}.tgz"
        name "Test Skip"
        desc "Skipped test cask"
        homepage "https://brew.sh"

        livecheck do
          skip
        end
      end,
      skip_with_message:                     Cask::Cask.new("test_skip_with_message") do
        version "0.0.1"

        url "https://brew.sh/test-#{version}.tgz"
        name "Test Skip"
        desc "Skipped test cask"
        homepage "https://brew.sh"

        livecheck do
          skip "Not maintained"
        end
      end,
    }
  end
  sig { returns(T::Hash[Symbol, T::Hash[Symbol, T::Hash[Symbol, T.untyped]]]) }
  let(:status_hashes) do
    {
      formula: {
        deprecated:          {
          formula:  "test_deprecated",
          cask:     nil,
          resource: nil,
          status:   "deprecated",
          messages: nil,
          meta:     {
            livecheck_defined: false,
            head_only:         false,
          },
        },
        disabled:            {
          formula:  "test_disabled",
          cask:     nil,
          resource: nil,
          status:   "disabled",
          messages: nil,
          meta:     {
            livecheck_defined: false,
            head_only:         false,
          },
        },
        versioned:           {
          formula:  "test@0.0.1",
          cask:     nil,
          resource: nil,
          status:   "versioned",
          messages: nil,
          meta:     {
            livecheck_defined: false,
            head_only:         false,
          },
        },
        head_only:           {
          formula:  "test_head_only",
          cask:     nil,
          resource: nil,
          status:   "error",
          messages: ["HEAD only formula must be installed to be checkable"],
          meta:     {
            livecheck_defined: false,
            head_only:         true,
          },
        },
        gist:                {
          formula:  "test_gist",
          cask:     nil,
          resource: nil,
          status:   "skipped",
          messages: ["Stable URL is a GitHub Gist"],
          meta:     {
            livecheck_defined: false,
            head_only:         false,
          },
        },
        google_code_archive: {
          formula:  "test_google_code_archive",
          cask:     nil,
          resource: nil,
          status:   "skipped",
          messages: ["Stable URL is from Google Code Archive"],
          meta:     {
            livecheck_defined: false,
            head_only:         false,
          },
        },
        internet_archive:    {
          formula:  "test_internet_archive",
          cask:     nil,
          resource: nil,
          status:   "skipped",
          messages: ["Stable URL is from Internet Archive"],
          meta:     {
            livecheck_defined: false,
            head_only:         false,
          },
        },
        skip:                {
          formula:  "test_skip",
          cask:     nil,
          resource: nil,
          status:   "skipped",
          messages: nil,
          meta:     {
            livecheck_defined: true,
            head_only:         false,
          },
        },
        skip_with_message:   {
          formula:  "test_skip_with_message",
          cask:     nil,
          resource: nil,
          status:   "skipped",
          messages: ["Not maintained"],
          meta:     {
            livecheck_defined: true,
            head_only:         false,
          },
        },
        skip_with_messages:  {
          formula:  "test_skip_with_messages",
          cask:     nil,
          resource: nil,
          status:   "skipped",
          messages: ["First message", "Second message"],
          meta:     {
            livecheck_defined: true,
            head_only:         false,
          },
        },
        error_with_messages: {
          formula:  "test_error_with_messages",
          cask:     nil,
          resource: nil,
          status:   "error",
          messages: ["First error", "Second error"],
          meta:     {
            livecheck_defined: true,
            head_only:         false,
          },
        },
      },
      cask:    {
        deprecated:          {
          formula:  nil,
          cask:     "test_deprecated",
          resource: nil,
          status:   "deprecated",
          messages: nil,
          meta:     {
            livecheck_defined: false,
            head_only:         false,
          },
        },
        disabled:            {
          formula:  nil,
          cask:     "test_disabled",
          resource: nil,
          status:   "disabled",
          messages: nil,
          meta:     {
            livecheck_defined: false,
            head_only:         false,
          },
        },
        extract_plist:       {
          formula:  nil,
          cask:     "test_extract_plist_skip",
          resource: nil,
          status:   "skipped",
          messages: ["Use `--extract-plist` to enable checking multiple casks with ExtractPlist strategy"],
          meta:     {
            livecheck_defined: true,
            head_only:         false,
          },
        },
        latest:              {
          formula:  nil,
          cask:     "test_latest",
          resource: nil,
          status:   "latest",
          messages: nil,
          meta:     {
            livecheck_defined: false,
            head_only:         false,
          },
        },
        unversioned:         {
          formula:  nil,
          cask:     "test_unversioned",
          resource: nil,
          status:   "unversioned",
          messages: nil,
          meta:     {
            livecheck_defined: false,
            head_only:         false,
          },
        },
        skip:                {
          formula:  nil,
          cask:     "test_skip",
          resource: nil,
          status:   "skipped",
          messages: nil,
          meta:     {
            livecheck_defined: true,
            head_only:         false,
          },
        },
        skip_with_message:   {
          formula:  nil,
          cask:     "test_skip_with_message",
          resource: nil,
          status:   "skipped",
          messages: ["Not maintained"],
          meta:     {
            livecheck_defined: true,
            head_only:         false,
          },
        },
        skip_with_messages:  {
          formula:  nil,
          cask:     "test_skip_with_messages",
          resource: nil,
          status:   "skipped",
          messages: ["First message", "Second message"],
          meta:     {
            livecheck_defined: true,
            head_only:         false,
          },
        },
        error_with_messages: {
          formula:  nil,
          cask:     "test_error_with_messages",
          resource: nil,
          status:   "error",
          messages: ["First error", "Second error"],
          meta:     {
            livecheck_defined: true,
            head_only:         false,
          },
        },
      },
    }
  end

  describe "::skip_information" do
    context "when a formula without a `livecheck` block is deprecated" do
      it "skips" do
        expect(skip_conditions.skip_information(formulae[:deprecated]))
          .to eq(status_hashes.fetch(:formula).fetch(:deprecated))
      end
    end

    context "when a formula without a `livecheck` block is disabled" do
      it "skips" do
        expect(skip_conditions.skip_information(formulae[:disabled]))
          .to eq(status_hashes.fetch(:formula).fetch(:disabled))
      end
    end

    context "when a formula is only disabled on the current arch" do
      it "does not skip" do
        expect(skip_conditions.skip_information(formulae[:partially_disabled_arch])).to be_nil
      end
    end

    context "when a formula is only disabled on the current OS" do
      it "does not skip" do
        expect(skip_conditions.skip_information(formulae[:partially_disabled_os])).to be_nil
      end
    end

    context "when a formula without a `livecheck` block is versioned" do
      it "skips" do
        expect(skip_conditions.skip_information(formulae[:versioned]))
          .to eq(status_hashes.fetch(:formula).fetch(:versioned))
      end
    end

    context "when a formula is HEAD-only and not installed" do
      it "skips" do
        expect(skip_conditions.skip_information(formulae[:head_only]))
          .to eq(status_hashes.fetch(:formula).fetch(:head_only))
      end
    end

    context "when a formula without a `livecheck` block has a GitHub Gist stable URL" do
      it "skips" do
        expect(skip_conditions.skip_information(formulae[:gist]))
          .to eq(status_hashes.fetch(:formula).fetch(:gist))
      end
    end

    context "when a formula without a `livecheck` block has a Google Code Archive stable URL" do
      it "skips" do
        expect(skip_conditions.skip_information(formulae[:google_code_archive]))
          .to eq(status_hashes.fetch(:formula).fetch(:google_code_archive))
      end
    end

    context "when a formula without a `livecheck` block has an Internet Archive stable URL" do
      it "skips" do
        expect(skip_conditions.skip_information(formulae[:internet_archive]))
          .to eq(status_hashes.fetch(:formula).fetch(:internet_archive))
      end
    end

    context "when a formula has a `livecheck` block containing `skip`" do
      it "skips", :aggregate_failures do
        expect(skip_conditions.skip_information(formulae[:skip]))
          .to eq(status_hashes.fetch(:formula).fetch(:skip))

        expect(skip_conditions.skip_information(formulae[:skip_with_message]))
          .to eq(status_hashes.fetch(:formula).fetch(:skip_with_message))
      end
    end

    context "when a cask without a `livecheck` block is deprecated" do
      it "skips" do
        expect(skip_conditions.skip_information(casks[:deprecated]))
          .to eq(status_hashes.fetch(:cask).fetch(:deprecated))
      end
    end

    context "when a cask without a `livecheck` block is disabled" do
      it "skips" do
        expect(skip_conditions.skip_information(casks[:disabled]))
          .to eq(status_hashes.fetch(:cask).fetch(:disabled))
      end
    end

    context "when a cask is only disabled on the current arch" do
      it "does not skip" do
        expect(skip_conditions.skip_information(casks[:partially_disabled_arch])).to be_nil
      end
    end

    context "when a cask is only disabled on the current OS" do
      it "does not skip" do
        expect(skip_conditions.skip_information(casks[:partially_disabled_os])).to be_nil
      end
    end

    context "when a cask without a `livecheck` block is deprecated" \
            "with a future disable date because `:fails_gatekeeper_check`" do
      it "does not skip" do
        expect(skip_conditions.skip_information(casks[:future_disable_fails_gatekeeper_check])).to be_nil
      end
    end

    context "when a cask has a `livecheck` block using `ExtractPlist` and `--extract-plist` is not used" do
      it "skips" do
        expect(skip_conditions.skip_information(casks[:extract_plist], extract_plist: false))
          .to eq(status_hashes.fetch(:cask).fetch(:extract_plist))
      end
    end

    context "when a cask without a `livecheck` block has `version :latest`" do
      it "skips" do
        expect(skip_conditions.skip_information(casks[:latest]))
          .to eq(status_hashes.fetch(:cask).fetch(:latest))
      end
    end

    context "when a cask without a `livecheck` block has an unversioned URL" do
      it "skips" do
        expect(skip_conditions.skip_information(casks[:unversioned]))
          .to eq(status_hashes.fetch(:cask).fetch(:unversioned))
      end
    end

    context "when a cask has a `livecheck` block containing `skip`" do
      it "skips", :aggregate_failures do
        expect(skip_conditions.skip_information(casks[:skip]))
          .to eq(status_hashes.fetch(:cask).fetch(:skip))

        expect(skip_conditions.skip_information(casks[:skip_with_message]))
          .to eq(status_hashes.fetch(:cask).fetch(:skip_with_message))
      end
    end

    it "returns nil for a non-skippable formula" do
      expect(skip_conditions.skip_information(formulae[:basic])).to be_nil
    end

    it "returns nil for a non-skippable cask" do
      expect(skip_conditions.skip_information(casks[:basic])).to be_nil
    end
  end

  describe "::referenced_skip_information" do
    let(:original_name) { "original" }

    context "when a formula without a `livecheck` block is deprecated" do
      it "errors" do
        expect { skip_conditions.referenced_skip_information(formulae[:deprecated], original_name) }
          .to raise_error(RuntimeError, "Referenced formula (test_deprecated) is skipped as deprecated")
      end
    end

    context "when a formula without a `livecheck` block is disabled" do
      it "errors" do
        expect { skip_conditions.referenced_skip_information(formulae[:disabled], original_name) }
          .to raise_error(RuntimeError, "Referenced formula (test_disabled) is skipped as disabled")
      end
    end

    context "when a formula without a `livecheck` block is versioned" do
      it "errors" do
        expect { skip_conditions.referenced_skip_information(formulae[:versioned], original_name) }
          .to raise_error(RuntimeError, "Referenced formula (test@0.0.1) is skipped as versioned")
      end
    end

    context "when a formula is HEAD-only and not installed" do
      it "skips" do
        expect(skip_conditions.referenced_skip_information(formulae[:head_only], original_name))
          .to eq(status_hashes.fetch(:formula).fetch(:head_only).merge({ formula: original_name }))
      end
    end

    context "when a formula without a `livecheck` block has a GitHub Gist stable URL" do
      it "errors" do
        expect { skip_conditions.referenced_skip_information(formulae[:gist], original_name) }
          .to raise_error(RuntimeError, "Referenced formula (test_gist) is automatically skipped")
      end
    end

    context "when a formula without a `livecheck` block has a Google Code Archive stable URL" do
      it "errors" do
        expect { skip_conditions.referenced_skip_information(formulae[:google_code_archive], original_name) }
          .to raise_error(RuntimeError, "Referenced formula (test_google_code_archive) is automatically skipped")
      end
    end

    context "when a formula without a `livecheck` block has an Internet Archive stable URL" do
      it "errors" do
        expect { skip_conditions.referenced_skip_information(formulae[:internet_archive], original_name) }
          .to raise_error(RuntimeError, "Referenced formula (test_internet_archive) is automatically skipped")
      end
    end

    context "when a formula has a `livecheck` block containing `skip`" do
      it "skips", :aggregate_failures do
        expect(skip_conditions.referenced_skip_information(formulae[:skip], original_name))
          .to eq(status_hashes.fetch(:formula).fetch(:skip).merge({ formula: original_name }))

        expect(skip_conditions.referenced_skip_information(formulae[:skip_with_message], original_name))
          .to eq(status_hashes.fetch(:formula).fetch(:skip_with_message).merge({ formula: original_name }))
      end
    end

    context "when a cask without a `livecheck` block is deprecated" do
      it "errors" do
        expect { skip_conditions.referenced_skip_information(casks[:deprecated], original_name) }
          .to raise_error(RuntimeError, "Referenced cask (test_deprecated) is skipped as deprecated")
      end
    end

    context "when a cask without a `livecheck` block is disabled" do
      it "errors" do
        expect { skip_conditions.referenced_skip_information(casks[:disabled], original_name) }
          .to raise_error(RuntimeError, "Referenced cask (test_disabled) is skipped as disabled")
      end
    end

    context "when a cask has a `livecheck` block using `ExtractPlist` and `--extract-plist` is not used" do
      it "skips" do
        expect do
          skip_conditions.referenced_skip_information(casks[:extract_plist], original_name, extract_plist: false)
        end
          .to raise_error(RuntimeError, "Referenced cask (test_extract_plist_skip) is automatically skipped")
      end
    end

    context "when a cask without a `livecheck` block has `version :latest`" do
      it "errors" do
        expect { skip_conditions.referenced_skip_information(casks[:latest], original_name) }
          .to raise_error(RuntimeError, "Referenced cask (test_latest) is skipped as latest")
      end
    end

    context "when a cask without a `livecheck` block has an unversioned URL" do
      it "errors" do
        expect { skip_conditions.referenced_skip_information(casks[:unversioned], original_name) }
          .to raise_error(RuntimeError, "Referenced cask (test_unversioned) is skipped as unversioned")
      end
    end

    context "when a cask has a `livecheck` block containing `skip`" do
      it "skips", :aggregate_failures do
        expect(skip_conditions.referenced_skip_information(casks[:skip], original_name))
          .to eq(status_hashes.fetch(:cask).fetch(:skip).merge({ cask: original_name }))

        expect(skip_conditions.referenced_skip_information(casks[:skip_with_message], original_name))
          .to eq(status_hashes.fetch(:cask).fetch(:skip_with_message).merge({ cask: original_name }))
      end
    end

    context "when a resource has a `livecheck` block containing `skip`" do
      it "skips using the original name" do
        resource = Resource.new("test_resource") do
          url "https://brew.sh/test_resource-1.0.tar.gz"
          livecheck { skip "Not maintained" }
        end

        expect(skip_conditions.referenced_skip_information(resource, original_name)).to eq({
          formula:  nil,
          cask:     nil,
          resource: original_name,
          status:   "skipped",
          messages: ["Not maintained"],
          meta:     { livecheck_defined: true, head_only: false },
        })
      end
    end

    it "returns nil for a non-skippable formula" do
      expect(skip_conditions.referenced_skip_information(formulae[:basic], original_name)).to be_nil
    end

    it "returns nil for a non-skippable cask" do
      expect(skip_conditions.referenced_skip_information(casks[:basic], original_name)).to be_nil
    end
  end

  describe "::print_skip_information" do
    context "when a formula without a `livecheck` block is deprecated" do
      it "prints skip information" do
        expect { skip_conditions.print_skip_information(status_hashes.fetch(:formula).fetch(:deprecated)) }
          .to output("test_deprecated: deprecated\n").to_stdout
          .and not_to_output.to_stderr
      end
    end

    context "when a formula without a `livecheck` block is disabled" do
      it "prints skip information" do
        expect { skip_conditions.print_skip_information(status_hashes.fetch(:formula).fetch(:disabled)) }
          .to output("test_disabled: disabled\n").to_stdout
          .and not_to_output.to_stderr
      end
    end

    context "when a formula without a `livecheck` block is versioned" do
      it "prints skip information" do
        expect { skip_conditions.print_skip_information(status_hashes.fetch(:formula).fetch(:versioned)) }
          .to output("test@0.0.1: versioned\n").to_stdout
          .and not_to_output.to_stderr
      end
    end

    context "when a formula is HEAD-only and not installed" do
      it "prints skip information" do
        expect { skip_conditions.print_skip_information(status_hashes.fetch(:formula).fetch(:head_only)) }
          .to output("test_head_only: HEAD only formula must be installed to be checkable\n").to_stdout
          .and not_to_output.to_stderr
      end
    end

    context "when a formula has a GitHub Gist stable URL" do
      it "prints skip information" do
        expect { skip_conditions.print_skip_information(status_hashes.fetch(:formula).fetch(:gist)) }
          .to output("test_gist: skipped - Stable URL is a GitHub Gist\n").to_stdout
          .and not_to_output.to_stderr
      end
    end

    context "when a formula has a Google Code Archive stable URL" do
      it "prints skip information" do
        expect { skip_conditions.print_skip_information(status_hashes.fetch(:formula).fetch(:google_code_archive)) }
          .to output("test_google_code_archive: skipped - Stable URL is from Google Code Archive\n").to_stdout
          .and not_to_output.to_stderr
      end
    end

    context "when a formula has an Internet Archive stable URL" do
      it "prints skip information" do
        expect { skip_conditions.print_skip_information(status_hashes.fetch(:formula).fetch(:internet_archive)) }
          .to output("test_internet_archive: skipped - Stable URL is from Internet Archive\n").to_stdout
          .and not_to_output.to_stderr
      end
    end

    context "when a formula has a `livecheck` block containing `skip`" do
      it "prints skip information", :aggregate_failures do
        expect { skip_conditions.print_skip_information(status_hashes.fetch(:formula).fetch(:skip)) }
          .to output("test_skip: skipped\n").to_stdout
          .and not_to_output.to_stderr

        expect { skip_conditions.print_skip_information(status_hashes.fetch(:formula).fetch(:skip_with_message)) }
          .to output("test_skip_with_message: skipped - Not maintained\n").to_stdout
          .and not_to_output.to_stderr
      end
    end

    context "when a formula produces multiple messages" do
      it "prints skip information", :aggregate_failures do
        expect do
          skip_conditions.print_skip_information(status_hashes.fetch(:formula).fetch(:skip_with_messages))
        end.to output(
          "test_skip_with_messages: skipped - First message; Second message\n",
        ).to_stdout.and not_to_output.to_stderr

        expect do
          skip_conditions.print_skip_information(status_hashes.fetch(:formula).fetch(:error_with_messages))
        end.to output(
          "test_error_with_messages: First error; Second error\n",
        ).to_stdout.and not_to_output.to_stderr
      end
    end

    context "when the cask is deprecated without a `livecheck` block" do
      it "prints skip information" do
        expect { skip_conditions.print_skip_information(status_hashes.fetch(:cask).fetch(:deprecated)) }
          .to output("test_deprecated: deprecated\n").to_stdout
          .and not_to_output.to_stderr
      end
    end

    context "when the cask is disabled without a `livecheck` block" do
      it "prints skip information" do
        expect { skip_conditions.print_skip_information(status_hashes.fetch(:cask).fetch(:disabled)) }
          .to output("test_disabled: disabled\n").to_stdout
          .and not_to_output.to_stderr
      end
    end

    context "when the cask has `version :latest` without a `livecheck` block" do
      it "prints skip information" do
        expect { skip_conditions.print_skip_information(status_hashes.fetch(:cask).fetch(:latest)) }
          .to output("test_latest: latest\n").to_stdout
          .and not_to_output.to_stderr
      end
    end

    context "when the cask has an unversioned URL without a `livecheck` block" do
      it "prints skip information" do
        expect { skip_conditions.print_skip_information(status_hashes.fetch(:cask).fetch(:unversioned)) }
          .to output("test_unversioned: unversioned\n").to_stdout
          .and not_to_output.to_stderr
      end
    end

    context "when the cask has a `livecheck` block containing `skip`" do
      it "prints skip information", :aggregate_failures do
        expect { skip_conditions.print_skip_information(status_hashes.fetch(:cask).fetch(:skip)) }
          .to output("test_skip: skipped\n").to_stdout
          .and not_to_output.to_stderr

        expect { skip_conditions.print_skip_information(status_hashes.fetch(:cask).fetch(:skip_with_message)) }
          .to output("test_skip_with_message: skipped - Not maintained\n").to_stdout
          .and not_to_output.to_stderr
      end
    end

    context "when a cask produces multiple messages" do
      it "prints skip information", :aggregate_failures do
        expect do
          skip_conditions.print_skip_information(status_hashes.fetch(:cask).fetch(:skip_with_messages))
        end.to output(
          "test_skip_with_messages: skipped - First message; Second message\n",
        ).to_stdout.and not_to_output.to_stderr

        expect do
          skip_conditions.print_skip_information(status_hashes.fetch(:cask).fetch(:error_with_messages))
        end.to output(
          "test_error_with_messages: First error; Second error\n",
        ).to_stdout.and not_to_output.to_stderr
      end
    end

    context "when a resource is skipped" do
      it "prints the indented resource name with the skip message" do
        expect do
          skip_conditions.print_skip_information(
            {
              formula:  nil,
              cask:     nil,
              resource: "test_resource",
              status:   "skipped",
              messages: ["Not maintained"],
              meta:     { livecheck_defined: true, head_only: false },
            },
          )
        end.to output("  test_resource: skipped - Not maintained\n").to_stdout.and not_to_output.to_stderr
      end
    end

    context "with a name but no status or messages" do
      it "prints nothing" do
        expect { skip_conditions.print_skip_information({ formula: "test", status: "" }) }
          .to not_to_output.to_stdout
          .and not_to_output.to_stderr
      end
    end

    context "with a blank parameter" do
      it "prints nothing" do
        expect { skip_conditions.print_skip_information({}) }
          .to not_to_output.to_stdout
          .and not_to_output.to_stderr
      end
    end
  end
end
