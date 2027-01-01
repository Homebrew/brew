# typed: strict
# frozen_string_literal: true

module Homebrew
  module Vulns
    module OsvExport
      sig { params(ranges: T.untyped).returns(T::Boolean) }
      def self.ranges_open?(ranges)
        return false unless ranges.is_a?(Array)
        return false if ranges.empty?

        states = ranges.map { |range| range_state(range) }
        states.exclude?(:invalid) && states.include?(:open)
      end

      # True when `fixed` can close every reviewed open Homebrew ecosystem
      # range. Terminal ranges are unchanged; invalid ranges remain eligible
      # for the existing repair path.
      sig { params(ranges: T.untyped, fixed: String).returns(T::Boolean) }
      def self.fixed_follows?(ranges, fixed)
        fixed_version = PkgVersion.parse(fixed)
        Array(ranges).all? do |range|
          next true unless range.is_a?(Hash)
          next true if (range["type"] || range[:type]) != "ECOSYSTEM"
          next true if range_state(range) != :open

          event = Array(range["events"] || range[:events]).rfind do |item|
            item.is_a?(Hash) && (item.key?("introduced") || item.key?(:introduced))
          end
          introduced = event&.[]("introduced") || event&.[](:introduced)
          introduced.is_a?(String) && fixed_version > PkgVersion.parse(introduced)
        rescue ArgumentError
          false
        end
      rescue ArgumentError
        false
      end

      # True when `introduced` is compatible with every reviewed Homebrew
      # ecosystem range. Open ranges are already affected and remain unchanged;
      # terminal ranges must end before the new boundary. Other OSV range types
      # (notably GIT commit ranges) are ignored.
      sig { params(ranges: T.untyped, introduced: String).returns(T::Boolean) }
      def self.reintroduction_follows?(ranges, introduced)
        ecosystem_ranges = select_ecosystem_ranges(Array(ranges))
        return false if ecosystem_ranges.empty?

        introduced_version = PkgVersion.parse(introduced)
        ecosystem_ranges.all? do |range|
          state = range_state(range)
          next true if state == :open
          next false if state != :terminal

          terminal = terminal_event(range)
          next false unless terminal

          terminal_key = TERMINAL_EVENT_KEYS.find do |key|
            terminal.key?(key) || terminal.key?(key.to_sym)
          end
          next false unless terminal_key

          terminal_version = terminal[terminal_key] || terminal[terminal_key.to_sym]
          next false unless terminal_version.is_a?(String)

          terminal_version = PkgVersion.parse(terminal_version)
          if terminal_key == "limit"
            introduced_version >= terminal_version
          else
            introduced_version > terminal_version
          end
        rescue ArgumentError
          false
        end
      rescue ArgumentError
        false
      end

      sig { params(ranges: T::Array[Object]).returns(T::Array[T::Hash[String, Object]]) }
      private_class_method def self.select_ecosystem_ranges(ranges)
        ranges.grep(Hash).select do |range|
          (range["type"] || range[:type]) == "ECOSYSTEM"
        end
      end

      sig { params(ranges: T.untyped).returns(T::Boolean) }
      def self.multiple_intervals?(ranges)
        Array(ranges).sum do |range|
          next 0 unless range.is_a?(Hash)

          Array(range[:events] || range["events"]).count do |event|
            event.is_a?(Hash) && (event.key?(:introduced) || event.key?("introduced"))
          end
        end > 1
      end
      private_class_method :multiple_intervals?

      sig { params(range: T.untyped).returns(Symbol) }
      def self.range_state(range)
        return :invalid unless range.is_a?(Hash)

        events = range["events"] || range[:events]
        return :invalid if !events.is_a?(Array) || events.empty?

        index = last_range_event_index(events)
        last = events[index] if index
        return :invalid unless last

        limit = last["limit"] || last[:limit]
        return :open if limit == "*"

        if last.key?("introduced") || last.key?(:introduced)
          :open
        else
          :terminal
        end
      end
      private_class_method :range_state

      sig { params(range: T.untyped).returns(T.nilable(T::Hash[T.untyped, T.untyped])) }
      def self.terminal_event(range)
        return unless range.is_a?(Hash)

        Array(range["events"] || range[:events]).rfind do |event|
          event.is_a?(Hash) && TERMINAL_EVENT_KEYS.any? do |key|
            event.key?(key) || event.key?(key.to_sym)
          end
        end
      end
      private_class_method :terminal_event
    end
  end
end
