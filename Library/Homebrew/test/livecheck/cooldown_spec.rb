# typed: true
# frozen_string_literal: true

require "livecheck/livecheck"

RSpec.describe Homebrew::Livecheck, :cask, :no_api do
  shared_examples "a registry with a release cooldown" do |strategy, url, prerelease|
    let(:cask) { Cask::CaskLoader.load("basic-cask") }
    let(:reference) { Cask::CaskLoader.load("livecheck-throttle") }
    let(:dates) { { "1.2.0" => "2026-04-01", "1.2.4" => "2026-04-02", "1.2.5" => "2026-04-04" } }

    def stub_registry(latest, history = nil)
      allow(Homebrew::Livecheck::Strategy).to receive(:page_content).and_return({ content: latest })
      return unless history

      allow(Utils::Curl).to receive_messages(
        curl_supports_fail_with_body?: true,
        curl_output:                   [history.to_json, "", instance_double(Process::Status, success?: true)],
      )
    end

    before do
      allow(DateTime).to receive(:now).and_return(DateTime.parse("2026-04-04T12:00:00Z"))
      allow(cask).to receive(:livecheck_defined?).and_return(true)
      cask.livecheck.url url
      case strategy
      when :crate
        cask.livecheck.strategy(:crate) { |json| json["vers"] }
        stub_registry(dates.map { |version, date| { vers: version, pubtime: date }.to_json }.join("\n"))
      when :npm
        cask.livecheck.strategy(:npm) { |json| json["version"] }
        stub_registry({ version: dates.keys.last }.to_json, { time: dates })
      when :pypi
        cask.livecheck.strategy(:pypi) { |json| json["releases"].keys.max }
        releases = dates.transform_values { |date| [{ url: "example.tar.gz", upload_time_iso_8601: date }] }
        stub_registry({ info: { version: dates.keys.last }, releases: }.to_json)
      when :ruby_gems
        cask.livecheck.strategy(:ruby_gems) { |json| json["version"] }
        history = dates.map do |version, date|
          { number: version, created_at: date, platform: "ruby", prerelease: version == prerelease }
        end
        stub_registry({ version: dates.keys.last }.to_json, history)
      end
    end

    it "selects the highest eligible release" do
      expect(described_class.bump_versions(cask, Version.new("1.2.3")))
        .to eq([Version.new("1.2.4"), Version.new("1.2.5")])
    end

    it "applies an inherited patch throttle to historical versions" do
      expect(described_class.bump_versions(cask, Version.new("1.2.0"), referenced_formula_or_cask: reference))
        .to eq([Version.new("1.2.0"), Version.new("1.2.5")])
    end

    it "does not accept an unlisted current version as a throttled match" do
      expect(described_class.bump_versions(cask, Version.new("1.2.3"), referenced_formula_or_cask: reference))
        .to eq([nil, Version.new("1.2.5")])
    end

    it "respects the local patch throttle exemption" do
      cask.livecheck.throttle 5
      expect(described_class.bump_versions(cask, Version.new("1.2.3"))).to eq([Version.new("1.2.5"), nil])
    end

    context "when the only release is a prerelease" do
      let(:dates) { { prerelease => "2026-04-04" } }

      it "does not promote a filtered release" do
        expect(described_class.bump_versions(cask, Version.new("1.2.3"))).to eq([nil, Version.new(prerelease)])
      end
    end
  end

  it "ignores yanked PyPI files and files with a different suffix" do
    files = [
      { url: "foo.tar.gz", yanked: true },
      { url: "foo.zip" },
      { url: "foo.tar.gz", upload_time_iso_8601: "2026-04-01" },
    ]
    content = { info: { version: "1.0" }, releases: { "1.0" => files } }.to_json

    expect(described_class.pypi_releases(content, ".tar.gz", current: "0.9", latest: "1.0"))
      .to eq([[["1.0", "2026-04-01", nil]], "1.0"])
  end

  it "keeps only Crate releases whose extracted version survived filtering" do
    release = ["v1.0", "2026-04-01", "1.0"]
    data = { releases: [release, ["v1.1-beta", "2026-04-02", "1.1-beta"]] }

    expect(described_class.registry_metadata("Crate", data, { "1.0" => Version.new("1.0") }))
      .to eq({ releases: [release] })
  end

  it "checks only RubyGems releases for the requested platform" do
    releases = [
      { number: "1.0", platform: "ruby", created_at: "2026-04-01" },
      { number: "1.1", platform: "java", created_at: "2026-04-02" },
    ]

    expect(described_class.rubygems_releases(releases.to_json, "java", current: "1.0"))
      .to eq([["1.1", "2026-04-02", nil]])
  end

  describe ".bump_versions" do
    {
      crate:     ["https://static.crates.io/crates/example/example-1.2.3.crate", "1.2.5-rc.1"],
      npm:       ["https://registry.npmjs.org/example/-/example-1.2.3.tgz", "1.2.5-rc.1"],
      pypi:      ["https://files.pythonhosted.org/packages/ab/cd/ef/example-1.2.3.tar.gz", "1.2.5rc1"],
      ruby_gems: ["https://rubygems.org/downloads/example-1.2.3.gem", "1.2.5.rc1"],
    }.each do |strategy, (url, prerelease)|
      context "with the #{strategy} strategy" do
        include_examples "a registry with a release cooldown", strategy, url, prerelease
      end
    end
  end
end
