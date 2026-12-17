# typed: strict
# frozen_string_literal: true

module Homebrew
  module Vulns
    module OsvExport
      sig {
        params(existing_ranges: T.untyped, incoming_ranges: T.untyped, initial_introduction: T::Boolean).returns(T.untyped)
      }
      def self.merge_range_transitions(existing_ranges, incoming_ranges, initial_introduction:)
        return incoming_ranges if !existing_ranges.is_a?(Array) || existing_ranges.empty?

        incoming_ranges = Array(incoming_ranges)
        if initial_introduction && multiple_intervals?(incoming_ranges)
          return existing_ranges.map.with_index do |range, index|
            next range if range_state(range) != :invalid

            replacement = incoming_ranges[index] || incoming_ranges.first
            next range unless replacement
            next replacement unless range.is_a?(Hash)

            range.merge("events" => replacement[:events] || replacement["events"])
          end
        end
        fixed = incoming_ranges.filter_map do |range|
          Array(range[:events] || range["events"]).rfind do |event|
            event.is_a?(Hash) && (event.key?(:fixed) || event.key?("fixed"))
          end
        end.first
        fixed_version = fixed&.[](:fixed) || fixed&.[]("fixed")
        introduced = incoming_ranges.filter_map do |range|
          Array(range[:events] || range["events"]).rfind do |event|
            next false unless event.is_a?(Hash)

            value = event[:introduced] || event["introduced"]
            value && value != "0"
          end
        end.first
        introduced_version = introduced&.[](:introduced) || introduced&.[]("introduced")
        has_invalid = existing_ranges.any? { |range| range_state(range) == :invalid }
        return existing_ranges if fixed_version.nil? && introduced_version.nil? && !has_invalid

        existing_ranges.map.with_index do |range, index|
          case range_state(range)
          when :invalid
            replacement = incoming_ranges[index] || incoming_ranges.first
            next range unless replacement

            if range.is_a?(Hash)
              events = replacement[:events] || replacement["events"]
              range.merge("events" => events)
            else
              replacement
            end
          when :open
            next range unless fixed_version
            next range if (range["type"] || range[:type]) != "ECOSYSTEM"

            events = Array(range["events"])
            last_event_index = events.rindex do |event|
              event.is_a?(Hash) && RANGE_EVENT_KEYS.any? do |key|
                event.key?(key) || event.key?(key.to_sym)
              end
            end
            last_event = events[last_event_index] if last_event_index
            if last_event && (last_event["limit"] || last_event[:limit]) == "*"
              events = events.dup
              events[last_event_index] = { "fixed" => fixed_version }
            else
              events << { "fixed" => fixed_version }
            end
            range.merge("events" => events)
          when :terminal
            next range if initial_introduction
            next range unless introduced_version
            next range if (range["type"] || range[:type]) != "ECOSYSTEM"

            events = Array(range["events"])
            range.merge("events" => [*events, { "introduced" => introduced_version }])
          else
            range
          end
        end
      end
      private_class_method :merge_range_transitions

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
