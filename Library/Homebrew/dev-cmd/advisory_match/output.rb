# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class AdvisoryMatch
      sig { returns(T::Boolean) }
      def text_mode?
        !args.json? && args.output.nil?
      end

      sig {
        params(matcher: Homebrew::Vulns::Match, formula: Formula,
               hits: T::Array[Homebrew::Vulns::Match::Hit]).void
      }
      def report(matcher, formula, hits)
        ohai "#{formula.name} #{formula.pkg_version}"
        if hits.empty?
          puts "  No advisories matched."
          return
        end
        hits.sort_by { |h| [-h.vulnerability.severity_level, h.canonical_id] }.each do |hit|
          v = hit.vulnerability
          status, = matcher.range_status(hit, formula_name: formula.name)
          state = case status&.state
          when nil then "uncomparable"
          when :affected
            upstream_fix = status&.fixed_in ? ", upstream fix #{status&.fixed_in}" : ""
            "AFFECTED#{upstream_fix}"
          when :fixed
            fixed_version = status&.fixed_in || "?"
            "fixed (upstream #{fixed_version})"
          else "not applicable"
          end
          summary = v.summary&.slice(0, 60)
          resource_note = hit.resource ? " (resource: #{hit.resource})" : ""
          summary_note = summary ? " — #{summary}" : ""
          puts "  #{hit.canonical_id} [#{hit.strategy}, #{matcher.confidence_for(hit, status)}] " \
               "#{v.severity_display} #{state}#{resource_note}#{summary_note}"
        end
      end

      sig { params(formula_names: T.nilable(T::Array[String])).returns(Emitter) }
      def build_emitter(formula_names: nil)
        if (dir = args.output)
          DirEmitter.new(dir, verbose: args.verbose?, close_open_ranges: !args.no_history?,
                         reconcile_history: args.reconcile_history?, formula_names:)
        elsif args.json?
          JsonEmitter.new
        else
          CountEmitter.new
        end
      end

      sig { params(matcher: Homebrew::Vulns::Match).void }
      def emit_index(matcher)
        tap = CoreTap.instance
        raise TapUnavailableError, tap.name unless tap.installed?

        index = tap.formula_names.each_with_object({}) do |name, h|
          identity = matcher.identify(Formulary.factory(name))
          next unless identity.identifiable?

          h[name] = {
            git_repo:          identity.git_repo,
            git_tag:           identity.git_tag,
            primary_package:   identity.primary_package&.to_h,
            resource_packages: identity.resource_packages.transform_values(&:to_h),
            distro_packages:   identity.distro_packages,
          }.compact
        rescue => e
          onoe "Error loading formula '#{name}': #{e}"
        end
        puts JSON.pretty_generate(index)
      end
    end
  end
end
