# typed: true
# frozen_string_literal: true

require "utils/gem_setup"

RSpec.describe Utils::GemSetup do
  let(:installed_path) { (mktmpdir/"installed").tap(&:mkpath).to_s }
  let(:missing_path) { (mktmpdir/"missing").to_s }

  around do |example|
    load_path = $LOAD_PATH.dup
    example.run
  ensure
    $LOAD_PATH.replace(load_path)
    described_class.remove_missing_bundler_load_paths!(0)
  end

  before do
    $LOAD_PATH.unshift(missing_path, installed_path)
    described_class.remove_missing_bundler_load_paths!(2)
  end

  it "removes bundler load paths that do not exist" do
    expect($LOAD_PATH).not_to include(missing_path)
  end

  it "adds bundler load paths back in their original order once they exist" do
    FileUtils.mkdir_p missing_path
    described_class.add_installed_bundler_load_paths!
    expect($LOAD_PATH.first(2)).to eq([missing_path, installed_path])
  end
end
