# typed: strict
# frozen_string_literal: true

require "utils/gem_setup"

RSpec.describe Utils::GemSetup do
  describe "::valid_gem_groups" do
    it "loads Bundler through the RubyGems require hook" do
      expect(described_class).to receive(:require).with("bundler").and_call_original

      described_class.valid_gem_groups
    end
  end

  describe "bundler load paths" do
    sig { returns([String, String]) }
    let(:missing_and_installed_paths) { [(mktmpdir/"missing").to_s, mktmpdir.to_s] }

    around do |example|
      load_path = $LOAD_PATH.dup
      example.run
    ensure
      $LOAD_PATH.replace(load_path) if load_path
      described_class.remove_missing_bundler_load_paths!(0)
    end

    before do
      $LOAD_PATH.unshift(*missing_and_installed_paths)
      described_class.remove_missing_bundler_load_paths!(2)
    end

    it "removes paths that do not exist" do
      expect($LOAD_PATH).not_to include(missing_and_installed_paths.first)
    end

    it "adds paths back in their original order once they exist" do
      FileUtils.mkdir_p missing_and_installed_paths.first
      described_class.add_installed_bundler_load_paths!
      expect($LOAD_PATH.first(2)).to eq(missing_and_installed_paths)
    end
  end
end
