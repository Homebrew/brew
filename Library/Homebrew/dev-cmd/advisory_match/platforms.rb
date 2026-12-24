# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class AdvisoryMatch
      sig { params(latest_macos: Symbol).returns(T::Array[[Symbol, Symbol]]) }
      def platforms(latest_macos)
        [[latest_macos, :arm], [latest_macos, :intel], [:linux, :arm], [:linux, :intel]]
      end

      sig {
        params(matcher: Homebrew::Vulns::Match, formula: Formula, hits: T::Array[Homebrew::Vulns::Match::Hit],
               outcomes: T::Hash[String, T::Array[Homebrew::Vulns::Match::ReconciledHistory]], latest_macos: Symbol,
               independent: T::Boolean, resource_hits: T::Array[Homebrew::Vulns::Match::Hit],
               _block: T.proc.params(view: Formula, platform_hits: T::Array[Homebrew::Vulns::Match::Hit],
                                     pending: T::Set[String]).void).void
      }
      def each_platform(matcher, formula, hits, outcomes, latest_macos:, independent: false, resource_hits: [],
                        &_block)
        platforms(latest_macos).each_with_index do |(os, arch), index|
          pending = outcomes.select do |_, results|
            results.all? { |result| [:range, :never_affected].include?(result.state) }
          end.keys.to_set
          break if pending.empty?

          Homebrew::SimulateSystem.with(os:, arch:) do
            # Reload under each platform: resources and primary sources can differ.
            begin
              if index.zero? || independent
                view = formula
                platform_hits = hits
              else
                view = Formulary.from_path(formula.path)
                platform_hits = matcher.dedup_by_aliases(matcher.advisories_for(view) + resource_hits)
              end
            rescue Homebrew::Vulns::OSV::Error
              raise
            rescue => e
              pending.each do |id|
                outcomes.fetch(id) << Homebrew::Vulns::Match::ReconciledHistory.new(
                  state: :unresolved, reasons: [:platform_unavailable],
                )
              end
              opoo "#{formula.name} (#{os}/#{arch}): #{e.message}"
              next
            end
            yield view, platform_hits, pending
          end
        end
      end

      sig { params(matcher: Homebrew::Vulns::Match).void }
      def report_history_load_failures(matcher)
        failures = matcher.history_load_failures
        return if failures.empty?

        revisions = failures.map { |failure| [failure.formula, failure.revision, failure.path] }.uniq.length
        formulae = failures.map(&:formula).uniq.length
        puts "  History loads: #{revisions} failed formula revisions across #{formulae} formulae " \
             "(#{failures.length} platform loads)"
        return unless args.verbose?

        failures.each do |failure|
          puts "    #{failure.formula}: #{failure.revision}:#{failure.path} [#{failure.platform}] " \
               "#{failure.error_class}: #{failure.message}"
        end
      end

      sig { params(formula_names: T.nilable(T::Array[String])).returns(T::Enumerator[Formula]) }
      def each_formula(formula_names: nil)
        return args.named.to_resolved_formulae.each if !args.all? && !args.formula_list

        raise UsageError, "`--all` does not take named arguments" if args.named.any?

        tap = CoreTap.instance
        raise TapUnavailableError, tap.name unless tap.installed?

        names = tap.formula_names
        if formula_names
          (formula_names - names).each do |name|
            opoo "#{name}: no longer in homebrew/core; leaving its records unchanged"
          end
          names &= formula_names
        end

        Enumerator.new do |y|
          names.each do |name|
            y << Formulary.factory(name)
          rescue => e
            onoe "Error loading formula '#{name}': #{e}"
          end
        end
      end
    end
  end
end
