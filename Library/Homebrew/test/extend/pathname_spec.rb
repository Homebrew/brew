# typed: strict
# frozen_string_literal: true

require "extend/pathname"

RSpec.describe Pathname do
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

    it "makes scripts read-only executable" do
      mktmpdir do |tmpdir|
        script = tmpdir/"wrapper_script"
        script.write_env_script "test", TEST: "bar"

        expect(script.stat.mode & 0777).to eq(0555)
      end
    end
  end

  describe ".env_script_all_files" do
    sig { returns(Pathname) }
    subject(:output_dir) { mktmpdir }

    sig { returns(Pathname) }
    let(:input_dir) { mktmpdir }

    before do
      FileUtils.touch input_dir/"foo"
      FileUtils.touch input_dir/"bar"
    end

    it "creates scripts for files with mixed environment key types", :aggregate_failures do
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

    context "when file already exists" do
      sig { returns(Pathname) }
      let(:input_dir) { mktmpdir }

      it "raises an exception" do
        FileUtils.touch input_dir/"foo"

        mktmpdir do |output_dir|
          FileUtils.touch output_dir/"foo"
          expect { input_dir.env_script_all_files(output_dir, FOO: "foo") }.to raise_error(Errno::EEXIST)
        end
      end
    end
  end
end
