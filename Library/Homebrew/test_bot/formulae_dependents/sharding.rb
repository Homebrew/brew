# typed: strict
# frozen_string_literal: true

module Homebrew
  module TestBot
    class FormulaeDependents
      sig {
        params(
          dependents: T::Array[DependentWithDependencies],
          shard:      String,
        ).returns(T::Array[DependentWithDependencies])
      }
      def dependents_for_shard(dependents, shard)
        unless shard.match?(%r{\A[1-9]\d*/[1-9]\d*\z})
          raise UsageError, "`--formulae-dependents-shard` must use the format <SHARD/TOTAL>."
        end

        shard_parts = shard.split("/", 2)
        shard_index = shard_parts.fetch(0).to_i
        shard_count = shard_parts.fetch(1).to_i
        if shard_index > shard_count
          raise UsageError, "`--formulae-dependents-shard` must not be greater than the total shard count."
        end

        return dependents if shard_count == 1

        dependents_by_name = dependents.to_h { |dependent, deps| [dependent.full_name, [dependent, deps]] }
        edges = dependents.to_h { |dependent, _| [dependent.full_name, T.let([], T::Array[String])] }

        dependents.each do |dependent, deps|
          deps.each do |dep|
            dep_name = dep.to_formula.full_name
            next unless edges.key?(dep_name)

            edges.fetch(dependent.full_name) << dep_name
            edges.fetch(dep_name) << dependent.full_name
          end
        end

        seen = T.let(Set.new, T::Set[String])
        groups = T.let([], T::Array[T::Array[DependentWithDependencies]])
        max_group_size = (dependents.size + shard_count - 1) / shard_count

        dependents_by_name.each_key do |dependent_name|
          next if seen.include?(dependent_name)

          group = T.let([], T::Array[DependentWithDependencies])
          queue = T.let([dependent_name], T::Array[String])

          while (name = queue.shift)
            next unless seen.add?(name)

            group << dependents_by_name.fetch(name)
            break if group.size >= max_group_size

            queue.concat(edges.fetch(name))
          end

          groups << group
        end

        shards = Array.new(shard_count) { T.let([], T::Array[DependentWithDependencies]) }
        distribute_groups(groups, shards)

        shards.fetch(shard_index - 1).sort_by { |dependent, _| dependent.full_name }
      end

      sig {
        params(
          dependents: T::Array[DependentWithDependencies],
          max:        Integer,
        ).returns([T::Array[DependentWithDependencies], T::Array[DependentWithDependencies]])
      }
      def split_source_dependents(dependents, max = MAX_DEPENDENTS_FROM_SOURCE)
        source_dependents, dependents = dependents.partition do |dependent, deps|
          next false unless build_dependent_from_source?(dependent)

          deps.all? do |d|
            bottled_or_built?(d.to_formula, @dependent_testing_formulae)
          end
        end

        return [source_dependents, dependents] if source_dependents.count <= max

        ohai "Only source building #{max} of #{source_dependents.count} dependents"

        @formula_install_ranks ||= begin
          analytics = begin
            require "api/analytics"
            Homebrew::API::Analytics.fetch "install", 90
          rescue ArgumentError
            {}
          end
          analytics["items"].to_a.each_with_object({}) do |item, hash|
            formula = item["formula"]
            number = item["number"]
            next if formula.blank? || number.blank?

            hash[formula.to_s] = number.to_i
          end
        end

        if @formula_install_ranks.present?
          last = @formula_install_ranks.each_value.max.to_i + 1
          source_dependents.sort_by! do |dependent, _|
            [@formula_install_ranks.fetch(dependent.full_name, last), dependent.full_name]
          end
        end
        dependents.concat(source_dependents.slice!(max..).to_a)
        [source_dependents, dependents]
      end

      private

      sig {
        params(groups: T::Array[T::Array[DependentWithDependencies]],
               shards: T::Array[T::Array[DependentWithDependencies]]).void
      }
      def distribute_groups(groups, shards)
        groups.sort_by { |group| [-group.count, group.map { |dependent, _| dependent.full_name }.min.to_s] }
              .each do |group|
          shortest = shards.min_by(&:length) || raise("No dependent shards available")
          shortest.concat(group)
        end
      end
    end
  end
end
