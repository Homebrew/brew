# typed: strict
# frozen_string_literal: true

require "resource"

RSpec.describe ResourceStageContext do
  describe "#to_s" do
    it "names the resource and where it is staged" do
      resource = Resource.new("test")
      resource.url("https://brew.sh/test-1.0.tar.gz")
      staging = Mktemp.new("test")

      expect(described_class.new(resource, staging).to_s)
        .to eq("<ResourceStageContext: resource=#{resource} staging=[Mktemp:  retain=false quiet=false]>")
    end
  end
end
