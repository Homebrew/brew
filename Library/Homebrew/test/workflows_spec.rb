# typed: strict
# frozen_string_literal: true

require "open3"
require "yaml"

RSpec.describe "Workflows" do
  before do
    ENV["GITHUB_EVENT_NAME"] = "workflow_dispatch"
    ENV["GITHUB_REPOSITORY"] = "Homebrew/brew"
    ENV["PR"] = ENV["PULL_REQUEST"] = "123"
    ENV["HEAD_SHA"] = ""
  end

  sig { params(workflow: String, step_id: String).returns(String) }
  def workflow_script(workflow, step_id)
    step = YAML.load_file(HOMEBREW_LIBRARY_PATH.parent.parent/".github/workflows/#{workflow}.yml")
               .fetch("jobs")
               .values
               .fetch(0)
               .fetch("steps")
               .find { |s| s["id"] == step_id }
    raise "Missing workflow step #{step_id}" unless step

    step.fetch("run")
  end

  sig { params(script: String, head_repository: String, api_status: Integer).returns(T.nilable(Integer)) }
  def run_step(script, head_repository, api_status)
    ENV["HEAD_REPOSITORY"] = head_repository
    ENV["API_STATUS"] = api_status.to_s
    _, _, status = Open3.capture3("/bin/bash", "-euo", "pipefail", "-c", <<~BASH)
      gh() {
        if [[ "$1" == "api" && "$2" == "repos/Homebrew/brew/pulls/123" ]]
        then
          printf '%s\\n' "$HEAD_REPOSITORY"
          return "$API_STATUS"
        fi
        exit 0
      }
      brew() { exit 0; }
      #{script}
    BASH

    status.exitstatus
  end

  test_each([
    ["Homebrew/brew", 0, 0],
    ["contributor/brew", 0, 1],
    ["Homebrew/other", 0, 1],
    ["null", 0, 1],
    ["Homebrew/brew", 1, 1],
  ]) do |head_repository, api_status, expected|
    it "checks vendor-gems for #{head_repository} with API status #{api_status}" do
      script = workflow_script("vendor-gems", "push-target")
      expect(run_step(script, head_repository, api_status)).to eq(expected)
    end

    it "allows tap-new-publish for #{head_repository} with API status #{api_status}" do
      script = workflow_script("tap-new-publish", "pull_bottles")
      expect(run_step(script, head_repository, api_status)).to eq(0)
    end
  end
end
