# typed: true
# frozen_string_literal: true

require "cask/cask_loader"
require "cask_dependent"

RSpec.describe CaskDependent do
  subject(:dependent) { described_class.new test_cask }

  let :test_cask do
    Cask::CaskLoader.from_content(+<<-RUBY)
      cask "testing" do
        depends_on formula: "baz"
        depends_on cask: "foo-cask"
        depends_on macos: :sequoia
      end
    RUBY
  end

  describe "#deps" do
    it "is the formula dependencies of the cask" do
      expect(dependent.deps.map(&:name))
        .to eq %w[baz]
    end
  end

  describe "#full_name" do
    it "is the full name of the cask" do
      expect(dependent.full_name).to eq("testing")
    end
  end

  describe "#requirements" do
    it "is the requirements of the cask" do
      expect(dependent.requirements.map(&:name))
        .to eq %w[foo-cask macos]
    end

    it "is not satisfied by a cask dependency that is not installed", :cask do
      cask_dependent = Cask::CaskLoader.from_content(+<<-RUBY)
        cask "testing-cask-dependency" do
          depends_on cask: "local-caffeine"
        end
      RUBY

      expect(described_class.new(cask_dependent).requirements.fetch(0)).not_to be_satisfied
    end
  end

  describe "#recursive_dependencies", :integration_test, :no_api do
    it "is all the dependencies of the cask" do
      setup_test_formula "foo"
      setup_test_formula "bar"
      setup_test_formula "baz", <<-RUBY
        url "https://brew.sh/baz-1.0"
        depends_on "bar"
      RUBY

      expect(dependent.recursive_dependencies.map(&:name))
        .to eq(%w[foo bar baz])
    end
  end

  describe "#recursive_requirements", :integration_test do
    it "is all the dependencies of the cask" do
      setup_test_formula "foo"
      setup_test_formula "bar"
      setup_test_formula "baz", <<-RUBY
        url "https://brew.sh/baz-1.0"
        depends_on "bar"
      RUBY

      expect(dependent.recursive_requirements.map(&:name))
        .to eq(%w[foo-cask macos])
    end
  end
end
