# typed: strict
# frozen_string_literal: true

require "extend/pathname"
require "language/java"
require "resource"

RSpec.describe Pathname do
  # Keep each Sorbet signature with its let declaration.
  # rubocop:disable RSpec/ScatteredLet
  sig { returns(Pathname) }
  let(:src) { mktmpdir }

  sig { returns(Pathname) }
  let(:dst) { mktmpdir }
  # rubocop:enable RSpec/ScatteredLet

  describe "::activate_extensions!", :every_os, :integration_test do
    it "makes `write` create missing parent directories" do
      file = dst/"missing/parent/file"

      ruby_script(TEST_FIXTURE_DIR/"scripts/pathname_activate_extensions.rb", file.to_s,
                  env: { "HOMEBREW_TEST_TMPDIR" => TEST_TMPDIR })

      expect(file.read).to eq("written")
    end
  end

  describe "#rpaths" do
    it "is empty for a path that is not a binary" do
      expect(src.rpaths).to eq([])
    end
  end

  describe "#install" do
    it "stages a resource into the directory" do
      resource = Resource.new("testball")

      expect(resource).to receive(:stage).with(dst)

      dst.install(resource)
    end

    it "installs only the chosen files of a staged resource", :aggregate_failures do
      resource = Resource.new("testball")
      allow(resource).to receive(:stage).and_yield
      FileUtils.touch [src/"chosen", src/"other"]

      dst.install(resource.files(src/"chosen"))

      expect(dst.children).to eq([dst/"chosen"])
      expect(src.children).to eq([src/"other"])
    end

    it "warns about an empty array" do
      expect { dst.install([]) }.to output(/Tried to install empty array to #{Regexp.escape(dst.to_s)}/).to_stderr
    end

    it "warns about an empty hash" do
      expect { dst.install({}) }.to output(/Tried to install empty hash to #{Regexp.escape(dst.to_s)}/).to_stderr
    end

    it "moves a symlink without following it", :aggregate_failures do
      target = src/"target"
      link = src/"link"
      FileUtils.touch target
      link.make_symlink(target)

      dst.install(link)

      expect((dst/"link").readlink).to eq(target)
      expect(link).not_to be_a_symlink
    end
  end

  describe "#install_metafiles" do
    before do
      (src/"README.md").write("readme")
      (src/"README.md").chmod 0600
      (src/"main.c").write("int main(void) { return 0; }")
      FileUtils.touch src/"COPYING"
      (src/"NEWS").mkpath
    end

    it "moves only non-empty metafiles and makes them world-readable", :aggregate_failures do
      dst.install_metafiles(src)

      expect(dst.children).to eq([dst/"README.md"])
      expect((dst/"README.md").stat.mode & 0777).to eq(0644)
    end

    it "moves the file a metafile symlink points to" do
      (src/"docs").mkpath
      (src/"docs/LICENSE.txt").write("licence")
      (src/"LICENSE").make_symlink(src/"docs/LICENSE.txt")

      dst.install_metafiles(src)

      expect((dst/"LICENSE.txt").read).to eq("licence")
    end
  end

  describe "#write_exec_script" do
    it "writes a script that executes each target", :aggregate_failures do
      bin = dst/"bin"
      bin.write_exec_script(src/"first", [(src/"second").to_s])

      expect((bin/"first").read).to eq(<<~SH)
        #!/bin/bash
        exec "#{src}/first" "$@"
      SH
      expect((bin/"second").read).to eq(<<~SH)
        #!/bin/bash
        exec "#{src}/second" "$@"
      SH
    end

    it "warns and writes nothing for an empty list of targets", :aggregate_failures do
      bin = dst/"bin"

      expect { bin.write_exec_script([]) }
        .to output(/Tried to write exec scripts to #{Regexp.escape(bin.to_s)} for an empty list of targets/)
        .to_stderr
      expect(bin).not_to exist
    end
  end

  describe "#write_jar_script" do
    it "writes a script that runs the jar with the requested Java" do
      allow(Language::Java).to receive(:overridable_java_home_env).with("21")
                                                                  .and_return({ JAVA_HOME: "${JAVA_HOME:-/jdk21}" })
      bin = dst/"bin"

      bin.write_jar_script(src/"test.jar", "test", "-Xmx1g", java_version: "21")

      expect((bin/"test").read).to eq(<<~SH)
        #!/bin/bash
        export JAVA_HOME="${JAVA_HOME:-/jdk21}"
        exec "${JAVA_HOME}/bin/java" -Xmx1g -jar "#{src}/test.jar" "$@"
      SH
    end
  end

  describe "#atomic_write" do
    it "replaces the content even if the ownership cannot be restored" do
      file = src/"file"
      file.write("old")
      allow(File).to receive(:chown).and_raise(Errno::EPERM)

      file.atomic_write("new")

      expect(file.read).to eq("new")
    end

    it "replaces the content even if the permissions cannot be restored" do
      file = src/"file"
      file.write("old")
      allow(File).to receive(:chmod).and_raise(Errno::EPERM)

      file.atomic_write("new")

      expect(file.read).to eq("new")
    end
  end

  describe ".write_env_script" do
    it "creates script with arguments" do
      mktmpdir do |tmpdir|
        (tmpdir/"wrapper_script").write_env_script tmpdir/"test", ["foo", "bar"], TEST: "baz"
        expect((tmpdir/"wrapper_script").read).to eq(<<~BASH)
          #!/bin/bash
          TEST="baz" exec "#{tmpdir}/test" foo bar "$@"
        BASH
      end
    end

    it "creates script without arguments" do
      mktmpdir do |tmpdir|
        env = { TEST: "bar" }
        env["TEST2"] = tmpdir/"baz"
        (tmpdir/"wrapper_script").write_env_script "test", env
        expect((tmpdir/"wrapper_script").read).to eq(<<~BASH)
          #!/bin/bash
          TEST="bar" TEST2="#{tmpdir}/baz" exec "test"  "$@"
        BASH
      end
    end

    it "creates script with a string of arguments" do
      script = dst/"wrapper_script"
      script.write_env_script src/"test", "--verbose", TEST: "baz"

      expect(script.read).to eq(<<~BASH)
        #!/bin/bash
        TEST="baz" exec "#{src}/test" --verbose "$@"
      BASH
    end

    it "makes scripts read-only executable" do
      mktmpdir do |tmpdir|
        script = tmpdir/"wrapper_script"
        script.write_env_script "test", TEST: "bar"

        expect(script.stat.mode & 0777).to eq(0555)
      end
    end
  end

  describe ".env_script_all_files" do
    it "creates scripts for files with mixed environment key types", :aggregate_failures do
      mktmpdir do |input_dir|
        FileUtils.touch input_dir/"foo"
        FileUtils.touch input_dir/"bar"

        mktmpdir do |output_dir|
          env = { FOO: "foo" }
          env["BAR"] = input_dir/"test"
          input_dir.env_script_all_files(output_dir, env)

          expect((input_dir/"foo").read).to eq(<<~BASH)
            #!/bin/bash
            FOO="foo" BAR="#{input_dir}/test" exec "#{output_dir}/foo"  "$@"
          BASH

          expect((input_dir/"bar").read).to eq(<<~BASH)
            #!/bin/bash
            FOO="foo" BAR="#{input_dir}/test" exec "#{output_dir}/bar"  "$@"
          BASH
        end
      end
    end

    it "raises an exception when file already exists" do
      mktmpdir do |input_dir|
        FileUtils.touch input_dir/"foo"

        mktmpdir do |output_dir|
          FileUtils.touch output_dir/"foo"
          expect { input_dir.env_script_all_files(output_dir, FOO: "foo") }.to raise_error(Errno::EEXIST)
        end
      end
    end
  end
end
