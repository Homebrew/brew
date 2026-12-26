# typed: strict
# frozen_string_literal: true

module Homebrew
  module TestBot
    class Step
      sig { params(message: String, title: String, file: String, line: T.nilable(Integer)).void }
      def puts_github_actions_annotation(message, title, file, line)
        return unless GitHub::Actions.env_set?

        type = if passed?
          :notice
        elsif ignored?
          :warning
        else
          :error
        end

        annotation = GitHub::Actions::Annotation.new(type, message, title:, file:, line:)
        puts annotation
      end

      sig { params(title: String, _block: T.proc.void).void }
      def puts_in_github_actions_group(title, &_block)
        puts "::group::#{title}" if GitHub::Actions.env_set?
        yield
        puts "::endgroup::" if GitHub::Actions.env_set?
      end

      sig { params(name: String).returns([T.nilable(String), T.nilable(Integer)]) }
      def annotation_location(name)
        formula = Formulary.factory(name)
        method_sym = command.fetch(1).to_sym
        method_location = formula.method(method_sym).source_location if formula.respond_to?(method_sym)

        if method_location.present? && (method_location.first == formula.path.to_s)
          method_location
        else
          [formula.path.to_s, nil]
        end
      rescue FormulaUnavailableError
        glob_result = @repository.glob("**/#{name}*").first&.to_s if @repository
        [glob_result, nil]
      end

      sig { params(output: String, max_kb: Integer, context_lines: Integer).returns(String) }
      def truncate_output(output, max_kb:, context_lines:)
        output_lines = output.lines
        first_error_index = output_lines.find_index do |line|
          !line.strip.match?(/^::error( .*)?::/) &&
            (line.match?(/\berror:\s+/i) || line.match?(/\bcmake error\b/i))
        end

        if first_error_index.blank?
          output = []

          # Collect up to max_kb worth of the last lines of output.
          output_lines.reverse_each do |line|
            # Check output.present? so that we at least have _some_ output.
            break if line.length + output.join.length > max_kb && output.present?

            output.unshift line
          end

          output.join
        else
          start = [first_error_index - context_lines, 0].max
          # Let GitHub Actions truncate us to 4KB if needed.
          output_lines.drop(start).join
        end
      end
    end
  end
end
