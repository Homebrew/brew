# typed: true
# frozen_string_literal: true

require "rspec/core/formatters/progress_formatter"
require "utils/github/actions"

class QuietProgressFormatter < RSpec::Core::Formatters::ProgressFormatter
  RSpec::Core::Formatters.register self, :seed

  def dump_summary(notification); end
  def close(notification); end

  sig { params(notification: RSpec::Core::Notifications::SeedNotification).void }
  def seed(notification)
    super if GitHub::Actions.env_set?
  end

  sig { params(notification: RSpec::Core::Notifications::FailedExampleNotification).void }
  def example_failed(notification)
    super
    annotate(:error, notification) if GitHub::Actions.env_set?
  end

  sig { params(notification: RSpec::Core::Notifications::ExampleNotification).void }
  def example_pending(notification)
    super
    annotate(:warning, notification) if GitHub::Actions.env_set?
  end

  private

  sig { params(type: Symbol, notification: RSpec::Core::Notifications::ExampleNotification).void }
  def annotate(type, notification)
    example = notification.example
    message = if notification.is_a?(RSpec::Core::Notifications::FailedExampleNotification)
      notification.message_lines.join("\n")
    else
      state = example.skip ? "Skipped" : "Pending"
      "#{state}: #{example.execution_result.pending_message}"
    end
    annotation = GitHub::Actions::Annotation.new(type, "#{example.full_description}\n\n#{message}",
                                                 file: example.metadata.fetch(:file_path),
                                                 line: example.metadata.fetch(:line_number))
    output.puts "\n#{annotation}"
  end
end
