# typed: strict
# frozen_string_literal: true

module Homebrew
  module Vulns
    module OsvExport
      sig {
        params(existing_ranges: Object, incoming_ranges: T::Array[GeneratedRange], initial_introduction: T::Boolean)
          .returns(T::Array[Object])
      }
      def self.merge_range_transitions(existing_ranges, incoming_ranges, initial_introduction:)
        return incoming_ranges if !existing_ranges.is_a?(Array) || existing_ranges.empty?

        # Complete incoming histories only repair invalid ranges.
        complete_history = initial_introduction && multiple_intervals?(incoming_ranges)
        fixed_version = explicit_fixed(incoming_ranges) unless complete_history
        introduced_version = explicit_reintroduction(incoming_ranges)

        existing_ranges.map.with_index do |range, index|
          case range_state(range)
          when :invalid
            replacement = incoming_ranges[index] || incoming_ranges.first
            if replacement.nil?
              range
            elsif range.is_a?(Hash)
              range.merge("events" => replacement[:events])
            else
              replacement
            end
          when :open
            next range if !fixed_version || !ecosystem_range?(range)

            events = Array(range["events"])
            last_event_index = events.rindex do |event|
              case symbolised(event)
              in { introduced: Object } | { fixed: Object } | { last_affected: Object } | { limit: Object } then true
              else false
              end
            end
            fixed_event = { "fixed" => fixed_version }
            last_event = last_event_index && symbolised(events.fetch(last_event_index))
            case [last_event_index, last_event]
            in [Integer => index, { limit: "*" }] then range.merge("events" => events.dup.fill(fixed_event, index, 1))
            else range.merge("events" => [*events, fixed_event])
            end
          when :terminal
            next range if initial_introduction || !introduced_version || !ecosystem_range?(range)

            range.merge("events" => [*Array(range["events"]), { "introduced" => introduced_version }])
          end
        end
      end
      private_class_method :merge_range_transitions

      sig { params(ranges: T::Array[GeneratedRange]).returns(T.nilable(String)) }
      def self.explicit_reintroduction(ranges)
        ranges.filter_map do |range|
          range[:events].filter_map { |event| event[:introduced] if event in { introduced: String } }
                        .rfind { |introduced| introduced != "0" }
        end.first
      end
      private_class_method :explicit_reintroduction

      sig { params(ranges: T::Array[GeneratedRange]).returns(T.nilable(String)) }
      def self.explicit_fixed(ranges)
        ranges.filter_map do |range|
          range[:events].filter_map { |event| event[:fixed] if event in { fixed: String } }.last
        end.first
      end
      private_class_method :explicit_fixed
    end
  end
end
