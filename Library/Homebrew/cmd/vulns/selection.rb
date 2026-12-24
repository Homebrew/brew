# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class Vulns
      sig { returns(T::Array[Formula]) }
      def formulae
        list = T.let([], T::Array[Formula])
        if (brewfile = args.brewfile)
          require "bundle/brewfile"
          list += Homebrew::Bundle::Brewfile.read(file: brewfile_path(brewfile))
                                            .entries
                                            .select { |e| e.type == :brew }
                                            .map { |e| Formulary.resolve(e.name) }
        end
        list += args.named.to_resolved_formulae if args.named.any?
        list = installed_formulae if !args.brewfile && args.no_named?
        list += list.flat_map { |f| f.recursive_dependencies.map(&:to_formula) } if args.deps?
        list.uniq(&:full_name)
      end

      sig { returns(T::Array[Formula]) }
      def installed_formulae
        Formula.racks.filter_map do |rack|
          Formulary.from_rack(rack)
        rescue Homebrew::UntrustedTapError => e
          untrusted_skipped << e.message.lines.first.to_s.strip
          unscanned_formulae[rack.basename.to_s] = "untrusted_tap"
          nil
        rescue
          unscanned_formulae[rack.basename.to_s] = "resolution_error"
          nil
        end.uniq(&:name)
      end

      sig { returns(T::Array[String]) }
      def untrusted_skipped
        @untrusted_skipped ||= T.let([], T.nilable(T::Array[String]))
      end

      # A bare `--brewfile` (no `=path`) yields `true` from OptionParser at
      # runtime; the generated RBI types it as `T.nilable(String)`, so accept
      # the wider type here and normalise `true`/`""` to the `nil` default.
      sig { params(value: T.nilable(T.any(String, TrueClass))).returns(T.nilable(String)) }
      def brewfile_path(value)
        value.presence if value.is_a?(String)
      end

      sig { returns(T::Hash[String, String]) }
      def unscanned_formulae
        @unscanned_formulae ||= T.let({}, T.nilable(T::Hash[String, String]))
      end
    end
  end
end
