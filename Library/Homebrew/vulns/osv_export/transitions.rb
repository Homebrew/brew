# typed: strict
# frozen_string_literal: true

module Homebrew
  module Vulns
    module OsvExport
      sig { params(events: T::Array[Object]).returns(T.nilable(Integer)) }
      def self.last_range_event_index(events)
        events.rindex do |event|
          event.is_a?(Hash) && RANGE_EVENT_KEYS.any? do |key|
            event.key?(key) || event.key?(key.to_sym)
          end
        end
      end
      private_class_method :last_range_event_index

      sig {
        params(existing_ranges: T.untyped, incoming_ranges: T.untyped, initial_introduction: T::Boolean).returns(T.untyped)
      }
      def self.merge_range_transitions(existing_ranges, incoming_ranges, initial_introduction:)
        return incoming_ranges if !existing_ranges.is_a?(Array) || existing_ranges.empty?

        incoming_ranges = Array(incoming_ranges)
        if initial_introduction && multiple_intervals?(incoming_ranges)
          return existing_ranges.map.with_index do |range, index|
            next range if range_state(range) != :invalid

            replace_invalid_range(range, incoming_ranges[index] || incoming_ranges.first)
          end
        end
        fixed_version = explicit_fixed(incoming_ranges)
        introduced_version = explicit_reintroduction(incoming_ranges)
        has_invalid = existing_ranges.any? { |range| range_state(range) == :invalid }
        return existing_ranges if fixed_version.nil? && introduced_version.nil? && !has_invalid

        existing_ranges.map.with_index do |range, index|
          case range_state(range)
          when :invalid
            replace_invalid_range(range, incoming_ranges[index] || incoming_ranges.first)
          when :open
            next range if !fixed_version || (range["type"] || range[:type]) != "ECOSYSTEM"

            range.merge("events" => fixed_range_events(Array(range["events"]), fixed_version))
          when :terminal
            next range if initial_introduction || !introduced_version
            next range if (range["type"] || range[:type]) != "ECOSYSTEM"

            events = Array(range["events"])
            range.merge("events" => [*events, { "introduced" => introduced_version }])
          else
            # Unreachable: `range_state` only returns the states handled above.
            # simplecov:disable
            range
            # simplecov:enable
          end
        end
      end
      private_class_method :merge_range_transitions

      sig { params(events: T::Array[Object], fixed_version: String).returns(T::Array[Object]) }
      def self.fixed_range_events(events, fixed_version)
        last_event_index = last_range_event_index(events)
        last_event = events[last_event_index] if last_event_index
        if last_event_index && last_event.is_a?(Hash) && (last_event["limit"] || last_event[:limit]) == "*"
          events = events.dup
          events[last_event_index] = { "fixed" => fixed_version }
        else
          events << { "fixed" => fixed_version }
        end
        events
      end
      private_class_method :fixed_range_events

      sig { params(range: T.anything, replacement: T.anything).returns(T.anything) }
      def self.replace_invalid_range(range, replacement)
        return range unless replacement

        case range
        when Hash
          case replacement
          when Hash
            return range.merge("events" => replacement[:events] || replacement["events"])
          end
        end
        replacement
      end
      private_class_method :replace_invalid_range

      sig { params(ranges: T.untyped).returns(T.nilable(String)) }
      def self.explicit_reintroduction(ranges)
        event = Array(ranges).filter_map do |range|
          Array(range[:events] || range["events"]).rfind do |event|
            next false unless event.is_a?(Hash)

            value = event[:introduced] || event["introduced"]
            value && value != "0"
          end
        end.first
        event[:introduced] || event["introduced"] if event
      end
      private_class_method :explicit_reintroduction

      sig { params(ranges: T.untyped).returns(T.nilable(String)) }
      def self.explicit_fixed(ranges)
        event = Array(ranges).filter_map do |range|
          Array(range[:events] || range["events"]).rfind do |item|
            item.is_a?(Hash) && (item.key?(:fixed) || item.key?("fixed"))
          end
        end.first
        event[:fixed] || event["fixed"] if event
      end
      private_class_method :explicit_fixed
    end
  end
end
