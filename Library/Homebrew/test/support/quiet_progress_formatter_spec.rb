# typed: strict
# frozen_string_literal: true

require "test/support/quiet_progress_formatter"

RSpec.describe QuietProgressFormatter do
  it "escapes failure annotations on GitHub Actions" do
    ENV["GITHUB_ACTIONS"] = "true"
    ENV["GITHUB_WORKSPACE"] = HOMEBREW_LIBRARY_PATH.to_s
    output = StringIO.new
    presenter = instance_double(RSpec::Core::Formatters::ExceptionPresenter,
                                message_lines: ["100%", "::warning::oops"])
    failure = RSpec::Core::Notifications::FailedExampleNotification.new(RSpec.current_example, presenter)
    described_class.new(output).example_failed(failure)

    expect(output.string).to match(%r{::error file=test/support/quiet_progress_formatter_spec.rb,line=\d+::})
                         .and include("100%25%0A::warning::oops")
  end

  it "reports pending examples as warnings on GitHub Actions" do
    ENV["GITHUB_ACTIONS"] = "true"
    output = StringIO.new
    pending = instance_double(RSpec::Core::Notifications::SkippedExampleNotification, example: RSpec.current_example)
    described_class.new(output).example_pending(pending)

    expect(output.string).to include("::warning file=")
  end
end
