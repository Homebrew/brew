# typed: strict
# frozen_string_literal: true

module OS
  module Mac
    module DependencyCollector
      extend T::Helpers

      requires_ancestor { ::DependencyCollector }

      sig { params(tags: T::Array[T.any(String, Symbol)]).returns(T.nilable(Dependency)) }
      def git_dep_if_needed(tags); end

      sig { params(tags: T::Array[T.any(String, Symbol)]).returns(Dependency) }
      def subversion_dep_if_needed(tags)
        Dependency.new("subversion", [*tags, :implicit])
      end

      sig { params(tags: T::Array[T.any(String, Symbol)]).returns(Dependency) }
      def cvs_dep_if_needed(tags)
        Dependency.new("cvs", [*tags, :implicit])
      end

      sig { params(tags: T::Array[T.any(String, Symbol)]).returns(T.nilable(Dependency)) }
      def xz_dep_if_needed(tags); end

      sig { params(tags: T::Array[T.any(String, Symbol)]).returns(T.nilable(Dependency)) }
      def unzip_dep_if_needed(tags); end

      sig { params(tags: T::Array[T.any(String, Symbol)]).returns(T.nilable(Dependency)) }
      def bzip2_dep_if_needed(tags); end
    end
  end
end

DependencyCollector.prepend(OS::Mac::DependencyCollector)
