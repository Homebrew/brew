# typed: strict
# frozen_string_literal: true

require "locale"
require "os/linux"

RSpec.describe OS::Linux do
  describe "::languages", :needs_linux do
    it "returns a list of all languages" do
      expect(described_class.languages).not_to be_empty
    end

    context "with `localectl`", :integration_test do
      # The languages are memoised for the life of a process, so a new one detects them.
      sig { params(locale_variables: T::Hash[String, String], locales: String).returns(T::Array[String]) }
      def languages_in_new_process(locale_variables, locales: "")
        bin = mktmpdir
        (bin/"localectl").write("#!/bin/sh\nprintf '#{locales}'\n")
        (bin/"localectl").chmod 0755
        inherited_locale_variables = ENV.keys.grep(/\A(?:LC_.+|LANG|LANGUAGE)\z/).to_h { |variable| [variable, nil] }
        stdout, = ruby_script(
          TEST_FIXTURE_DIR/"scripts/linux_host_detection.rb", "languages",
          env: { "HOMEBREW_TEST_TMPDIR" => TEST_TMPDIR, "PATH" => "#{bin}:#{ENV.fetch("PATH")}" }
                 .merge(inherited_locale_variables, locale_variables)
        )
        JSON.parse(stdout)
      end

      it "takes them from the locales that it lists" do
        expect(languages_in_new_process({ "LANG" => "fr_FR.UTF-8" }, locales: 'C.UTF-8\nen_GB.UTF-8\n'))
          .to eq(["C", "en-GB"])
      end

      it "takes them from the locale variables in the environment when it lists none" do
        expect(languages_in_new_process({ "LANG" => "fr_FR.UTF-8", "LC_ALL" => "de_DE.UTF-8" }))
          .to eq(["fr-FR", "de-DE"])
      end

      it "defaults to American English without locales or locale variables" do
        expect(languages_in_new_process({})).to eq(["en-US"])
      end
    end
  end

  describe "::language", :needs_linux do
    it "returns the first item from #languages" do
      expect(described_class.language).to eq(described_class.languages.first)
    end
  end

  describe "::'os_version'", :needs_linux do
    it "returns the OS version" do
      expect(described_class.os_version).not_to be_empty
    end

    context "with lsb_release" do
      sig { params(output: String).void }
      def install_lsb_release(output)
        bin = mktmpdir
        (bin/"lsb_release").write("#!/bin/sh\ncat <<'EOS'\n#{output}EOS\n")
        (bin/"lsb_release").chmod(0755)
        ENV["PATH"] = "#{bin}:/usr/bin:/bin"
      end

      it "appends the codename" do
        install_lsb_release("Description:\tUbuntu 24.04.1 LTS\nCodename:\tnoble\n")

        expect(described_class.os_version).to eq("Ubuntu 24.04.1 LTS (noble)")
      end

      it "omits a codename that is not applicable" do
        install_lsb_release("Description:\tFedora Linux 41\nCodename:\tn/a\n")

        expect(described_class.os_version).to eq("Fedora Linux 41")
      end

      it "fails when the output has no description" do
        install_lsb_release("No LSB modules are available.\n")

        expect { described_class.os_version }
          .to raise_error(SystemExit)
          .and output(/Failed to parse lsb_release output: "No LSB modules are available\.\\n"/).to_stderr
      end
    end

    context "without lsb_release" do
      before { ENV["PATH"] = mktmpdir.to_s }

      it "falls back to the version detected at startup" do
        stub_const("OS_VERSION", "Arch Linux")

        expect(described_class.os_version).to eq("Arch Linux")
      end

      it "is unknown when no version was detected at startup" do
        stub_const("OS_VERSION", "")

        expect(described_class.os_version).to eq("Unknown")
      end
    end
  end

  describe "::'wsl?'" do
    it "returns the WSL state" do
      expect(described_class.wsl?).to be(false)
    end
  end

  describe "::'inside_docker?'" do
    sig { returns(String) }
    def init_cgroup = "/proc/1/cgroup"

    before do
      allow(File).to receive(:file?).and_call_original
      ["/.dockerenv", "/run/.containerenv", init_cgroup].each do |path|
        allow(File).to receive(:file?).with(path).and_return(false)
      end
    end

    test_each(["/.dockerenv", "/run/.containerenv"]) do |environment_file|
      it "is true when #{environment_file} exists" do
        allow(File).to receive(:file?).with(environment_file).and_return(true)

        expect(described_class.inside_docker?).to be(true)
      end
    end

    it "is false without a control group file for the init process" do
      expect(described_class.inside_docker?).to be(false)
    end

    test_each_hash({
      "12:pids:/docker/0123456789abcdef\n" => true,
      "0::/init.scope\n"                   => false,
    }) do |cgroup, inside_docker|
      it "is #{inside_docker} when the init process is in the #{cgroup.chomp} control group" do
        allow(File).to receive(:file?).with(init_cgroup).and_return(true)
        allow(File).to receive(:read).and_call_original
        allow(File).to receive(:read).with(init_cgroup).and_return(cgroup)

        expect(described_class.inside_docker?).to be(inside_docker)
      end
    end
  end

  describe "::'wsl_version'", :needs_linux do
    it "returns the WSL version" do
      expect(described_class.wsl_version).to match(Version::NULL)
    end

    test_each_hash({
      "6.6.87.2-microsoft-standard-WSL2"  => "2 (Microsoft Store)",
      "5.10.16.3-microsoft-standard-WSL2" => "2",
      "4.4.0-19041-Microsoft"             => "1",
    }) do |kernel, wsl_version|
      it "is #{wsl_version} for the #{kernel} kernel" do
        allow(OS).to receive(:kernel_version).and_return(Version.new(kernel))

        expect(described_class.wsl_version.to_s).to eq(wsl_version)
      end
    end

    it "is null for a Microsoft kernel it does not recognise" do
      allow(OS).to receive(:kernel_version).and_return(Version.new("4.4.0-19041-MICROSOFT"))

      expect(described_class.wsl_version).to be_null
    end
  end
end
