# typed: strict
# frozen_string_literal: true

require "services/formulae"

RSpec.describe Homebrew::Services::Formulae do
  describe "#available_services" do
    it "wraps the installed formulae that have a service, sorted by name" do
      allow(Homebrew::Services::System).to receive_messages(launchctl?: true, systemctl?: false)
      allow(Formula).to receive(:installed).and_return([
        instance_double(Formula, name: "redis", service?: true),
        instance_double(Formula, name: "wget", service?: false),
        instance_double(Formula, name: "mysql", service?: true),
      ])

      expect(described_class.available_services.map(&:name)).to eq(%w[mysql redis])
    end
  end

  describe "#services_list" do
    it "empty list without available formulae" do
      allow(described_class).to receive(:available_services).and_return({})
      expect(described_class.services_list).to eq([])
    end

    it "list with available formulae", :aggregate_failures do
      formula = instance_double(Homebrew::Services::FormulaWrapper)
      expected = [
        {
          file:   Pathname.new("/Library/LaunchDaemons/file.plist"),
          name:   "formula",
          status: :known,
          user:   "root",
        },
      ]

      expect(formula).to receive(:to_hash).and_return(expected[0])
      allow(described_class).to receive(:available_services).and_return([formula])
      expect(described_class.services_list).to eq(expected)
    end
  end
end
