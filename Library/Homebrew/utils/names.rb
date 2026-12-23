# typed: strict
# frozen_string_literal: true

module Utils
  sig { params(full_name: String).returns(String) }
  def self.name_from_full_name(full_name)
    _, _, name = full_name.split("/", 3)

    name || full_name
  end

  # The names that `name` is a likely misspelling of, matched with and without their tap.
  sig { params(full_names: T::Array[String], name: String).returns(T::Array[String]) }
  def self.fuzzy_search(full_names, name)
    require "did_you_mean"

    names = full_names.map { |full_name| name_from_full_name(full_name) }
    DidYouMean::SpellChecker.new(dictionary: names | full_names)
                            .correct(name)
                            .map(&:to_s)
  end

  # The full names that `name` is a likely misspelling of, with or without their tap.
  sig { params(full_names: T::Array[String], name: String).returns(T::Array[String]) }
  def self.fuzzy_search_full_names(full_names, name)
    full_names_by_name = full_names.group_by { |full_name| name_from_full_name(full_name) }
    fuzzy_search(full_names, name).flat_map { |similar_name| full_names_by_name.fetch(similar_name, [similar_name]) }
  end

  sig { params(formula_or_cask: T.any(Formula, Cask::Cask)).returns(String) }
  def self.name_or_token(formula_or_cask)
    formula_or_cask.is_a?(Cask::Cask) ? formula_or_cask.token : formula_or_cask.name
  end

  # Returns the package name with its tap, including core taps, or its full name if tapless.
  sig { params(formula_or_cask: T.any(Formula, Cask::Cask)).returns(String) }
  def self.fully_qualified_name(formula_or_cask)
    tap = formula_or_cask.tap
    if tap && (tap.core_tap? || tap.core_cask_tap?)
      "#{tap.name}/#{formula_or_cask.full_name}"
    else
      formula_or_cask.full_name
    end
  end

  sig { params(full_name: String).returns(T.nilable(String)) }
  def self.tap_from_full_name(full_name)
    user, repository, name = full_name.split("/", 3)
    return unless name

    "#{user}/#{repository}"
  end

  # Whether `full_name` is fully-qualified with a tap prefix, e.g. `user/tap/name`.
  sig { params(full_name: String).returns(T::Boolean) }
  def self.full_name?(full_name)
    full_name.count("/") == 2
  end
end
