# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Unbottled
      private

      sig { void }
      def report_unbottled
        use_all_formulae = args.named.blank? && (args.total? || args.dependents?)

        ohai "Getting formulae..." if args.named.blank?

        if args.named.present?
          formulae = all_formulae = args.named.to_formulae
        elsif use_all_formulae
          formulae = all_formulae = Formula.all
          @sort = T.let(" (sorted by number of dependents)", T.nilable(String)) if args.dependents?
        else
          formula_installs = {}

          ohai "Getting analytics data..."
          analytics = Homebrew::API::Analytics.fetch "install", 90

          if analytics.blank?
            raise UsageError,
                  "default sort by analytics data requires " \
                  "`$HOMEBREW_NO_GITHUB_API` and `$HOMEBREW_NO_ANALYTICS` to be unset."
          end

          formulae = analytics["items"].filter_map do |i|
            f = i["formula"].split.first
            next if f.include?("/")
            next if formula_installs[f].present?

            formula_installs[f] = i["count"]
            begin
              Formula[f]
            rescue FormulaUnavailableError
              nil
            end
          end
          @sort = T.let(" (sorted by installs in the last 90 days; top 10,000 only)", T.nilable(String))

          all_formulae = Formula.all
        end

        formulae = bottle_candidates(formulae)
        all_formulae = bottle_candidates(all_formulae)

        ohai "Populating dependency tree..."

        deps_hash = {}
        uses_hash = {}

        all_formulae.each do |f|
          deps = Dependency.expand(f, cache_key: "unbottled") do |_, dep|
            next Dependable::PRUNE if dep.optional?
          end.map(&:to_formula)
          deps_hash[f.name] = deps

          deps.each { |dep| (uses_hash[dep.name] ||= []) << f }
        end

        if args.dependents?
          formula_dependents = {}
          formulae = formulae.sort_by { |f| formula_dependents[f.name] = uses_hash[f.name]&.length || 0 }.reverse
        elsif use_all_formulae
          output_total(formulae)
          return
        end

        noun, hash = if args.named.present?
          [nil, {}]
        elsif args.dependents?
          ["dependents", formula_dependents]
        else
          ["installs", formula_installs]
        end

        return if hash.nil?

        output_unbottled(formulae, deps_hash, noun, hash)
      end

      sig { params(formulae: T::Array[Formula]).void }
      def output_total(formulae)
        return unless @bottle_tag

        ohai "Unbottled :#{@bottle_tag} formulae"
        unbottled_formulae = formulae.count do |f|
          !f.bottle_specification.tag?(@bottle_tag, no_older_versions: true)
        end

        puts "#{unbottled_formulae}/#{formulae.length} remaining."
      end
    end
  end
end
