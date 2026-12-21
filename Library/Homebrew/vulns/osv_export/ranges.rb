# typed: strict
# frozen_string_literal: true

module Homebrew
  module Vulns
    module OsvExport
      # Generated ranges use symbol keys but ranges read from JSON use string
      # keys, so pattern match against a symbolised copy.
      sig { params(value: Object).returns(T.nilable(T::Hash[Symbol, Object])) }
      def self.symbolised(value)
        value.deep_symbolize_keys if value.is_a?(Hash)
      end
      private_class_method :symbolised

      sig { params(range: Object).returns(T::Boolean) }
      def self.ecosystem_range?(range)
        case symbolised(range)
        in { type: "ECOSYSTEM" } then true
        else false
        end
      end
      private_class_method :ecosystem_range?

      sig { params(ranges: Object).returns(T::Boolean) }
      def self.ranges_open?(ranges)
        return false if !ranges.is_a?(Array) || ranges.empty?

        states = ranges.map { |range| range_state(range) }
        states.exclude?(:invalid) && states.include?(:open)
      end

      # True when `fixed` can close every reviewed open Homebrew ecosystem
      # range. Terminal ranges are unchanged; invalid ranges remain eligible
      # for the existing repair path.
      sig { params(ranges: Object, fixed: String).returns(T::Boolean) }
      def self.fixed_follows?(ranges, fixed)
        fixed_version = PkgVersion.parse(fixed)
        Array(ranges).all? do |range|
          case symbolised(range)
          in { type: "ECOSYSTEM", events: Array => events } if range_state(range) == :open
            case events.rfind { |event| event in { introduced: _ } }
            in { introduced: String => introduced } then fixed_version > PkgVersion.parse(introduced)
            else false
            end
          else true
          end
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
      sig { params(ranges: Object, introduced: String).returns(T::Boolean) }
      def self.reintroduction_follows?(ranges, introduced)
        ecosystem_ranges = Array(ranges).select { |range| ecosystem_range?(range) }
        return false if ecosystem_ranges.empty?

        introduced_version = PkgVersion.parse(introduced)
        ecosystem_ranges.all? do |range|
          case range_state(range)
          when :open then true
          when :terminal
            case terminal_event(range)
            in { fixed: String => terminal_version }
              introduced_version > PkgVersion.parse(terminal_version)
            # Pattern alternatives cannot bind a variable, so this arm repeats the `fixed` one.
            # rubocop:disable Lint/DuplicateBranch
            in { last_affected: String => terminal_version }
              introduced_version > PkgVersion.parse(terminal_version)
            # rubocop:enable Lint/DuplicateBranch
            in { limit: String => terminal_version }
              introduced_version >= PkgVersion.parse(terminal_version)
            else false
            end
          else false
          end
        rescue ArgumentError
          false
        end
      rescue ArgumentError
        false
      end

      sig { params(ranges: T::Array[GeneratedRange]).returns(T::Boolean) }
      def self.multiple_intervals?(ranges)
        ranges.sum { |range| range[:events].count { |event| event in { introduced: String } } } > 1
      end
      private_class_method :multiple_intervals?

      sig { params(range: Object).returns(Symbol) }
      def self.range_state(range)
        case symbolised(range)
        in { events: Array => events }
          case events.rfind do |event|
            event in { introduced: _ } | { fixed: _ } | { last_affected: _ } | { limit: _ }
          end
          in { limit: "*" } | { introduced: _ } then :open
          in nil then :invalid
          else :terminal
          end
        else :invalid
        end
      end
      private_class_method :range_state

      sig { params(range: Object).returns(T.nilable(T::Hash[Symbol, Object])) }
      def self.terminal_event(range)
        case symbolised(range)
        in { events: Array => events }
          events.rfind { |event| event in { fixed: _ } | { last_affected: _ } | { limit: _ } }
        else nil
        end
      end
      private_class_method :terminal_event
    end
  end
end
