# typed: strict
# frozen_string_literal: true

class DependencyCollector
  sig { params(related_formula_names: T::Set[String]).returns(T.nilable(Dependency)) }
  def gcc_dep_if_needed(related_formula_names); end

  sig { params(related_formula_names: T::Set[String]).returns(T.nilable(Dependency)) }
  def glibc_dep_if_needed(related_formula_names); end

  # Names implicitly added to any formula's deps right now, reusing the same checks
  # `Formula#add_global_deps_to_spec` uses to inject them onto a real formula.
  # `downloads` adds the names that `resource_dep` can add for a formula's downloads.
  sig { params(downloads: T::Boolean).returns(T::Set[String]) }
  def implicit_dependency_names(downloads: false)
    deps = [gcc_dep_if_needed(Set.new), glibc_dep_if_needed(Set.new)]
    return deps.compact.to_set(&:name) unless downloads

    deps.push(git_dep_if_needed([]), curl_dep_if_needed([]), subversion_dep_if_needed([]), cvs_dep_if_needed([]),
              xz_dep_if_needed([]), zstd_dep_if_needed([]), unzip_dep_if_needed([]), bzip2_dep_if_needed([]))
    deps.compact.to_set(&:name).merge(%w[mercurial fossil breezy lha lzip libarchive p7zip])
  end

  sig { params(tags: T::Array[T.any(String, Symbol)]).returns(T.nilable(Dependency)) }
  def git_dep_if_needed(tags)
    require "utils/git"
    return if Utils::Git.available?

    Dependency.new("git", [*tags, :implicit])
  end

  sig { params(tags: T::Array[T.any(String, Symbol)]).returns(Dependency) }
  def curl_dep_if_needed(tags)
    Dependency.new("curl", [*tags, :implicit])
  end

  sig { params(tags: T::Array[T.any(String, Symbol)]).returns(T.nilable(Dependency)) }
  def subversion_dep_if_needed(tags)
    require "utils/svn"
    return if Utils::Svn.available?

    Dependency.new("subversion", [*tags, :implicit])
  end

  sig { params(tags: T::Array[T.any(String, Symbol)]).returns(T.nilable(Dependency)) }
  def cvs_dep_if_needed(tags)
    Dependency.new("cvs", [*tags, :implicit]) unless which("cvs")
  end

  sig { params(tags: T::Array[T.any(String, Symbol)]).returns(T.nilable(Dependency)) }
  def xz_dep_if_needed(tags)
    Dependency.new("xz", [*tags, :implicit]) unless which("xz")
  end

  sig { params(tags: T::Array[T.any(String, Symbol)]).returns(T.nilable(Dependency)) }
  def zstd_dep_if_needed(tags)
    Dependency.new("zstd", [*tags, :implicit]) unless which("zstd")
  end

  sig { params(tags: T::Array[T.any(String, Symbol)]).returns(T.nilable(Dependency)) }
  def unzip_dep_if_needed(tags)
    Dependency.new("unzip", [*tags, :implicit]) unless which("unzip")
  end

  sig { params(tags: T::Array[T.any(String, Symbol)]).returns(T.nilable(Dependency)) }
  def bzip2_dep_if_needed(tags)
    Dependency.new("bzip2", [*tags, :implicit]) unless which("bzip2")
  end

  sig { returns(T::Boolean) }
  def self.tar_needs_xz_dependency?
    !new.xz_dep_if_needed([]).nil?
  end

  sig { returns(T::Boolean) }
  def self.tar_needs_bzip2_dependency?
    !new.bzip2_dep_if_needed([]).nil?
  end
end
