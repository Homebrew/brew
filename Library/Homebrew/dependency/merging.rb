# typed: strict
# frozen_string_literal: true

class Dependency
  class << self
    sig { params(all: T::Array[Dependency]).returns(T::Array[Dependency]) }
    def merge_repeats(all)
      grouped = all.group_by(&:name)

      all.map(&:name).uniq.filter_map do |name|
        deps = grouped.fetch(name)
        dep  = deps.first
        next unless dep

        tags = merge_tags(deps)
        kwargs = {}
        kwargs[:bounds] = T.cast(dep, UsesFromMacOSDependency).bounds if dep.uses_from_macos?
        dep.class.new(name, tags, **kwargs)
      end
    end

    private

    sig { params(deps: T::Array[Dependency]).returns(T::Array[T.any(String, Symbol)]) }
    def merge_tags(deps)
      tags = merge_necessity(deps) + merge_temporality(deps) + deps.flat_map(&:option_tags).uniq
      tags << :test if deps.flat_map(&:tags).include?(:test)
      tags
    end

    sig { params(deps: T::Array[Dependency]).returns(T::Array[Symbol]) }
    def merge_necessity(deps)
      # Cannot use `deps.any?(&:required?)` here due to its definition.
      if deps.any? { |dep| !dep.recommended? && !dep.optional? }
        [] # Means required dependency.
      elsif deps.any?(&:recommended?)
        [:recommended]
      else # deps.all?(&:optional?)
        [:optional]
      end
    end

    sig { params(deps: T::Array[Dependency]).returns(T::Array[Symbol]) }
    def merge_temporality(deps)
      new_tags = []
      new_tags << :build if deps.all?(&:build?)
      new_tags << :implicit if deps.all?(&:implicit?)
      new_tags
    end
  end
end
