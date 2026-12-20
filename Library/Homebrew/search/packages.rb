# typed: strict
# frozen_string_literal: true

require "cask/exceptions"

module Homebrew
  module Search
    # Raised for a formula or cask that exists but cannot be loaded, which search lists by name.
    UNLOADABLE_PACKAGE_ERRORS = [
      Homebrew::UntrustedTapError,
      FormulaUnreadableErrorModule, FormulaClassUnavailableErrorModule,
      Cask::CaskUnreadableError, Cask::CaskInvalidError
    ].freeze
    private_constant :UNLOADABLE_PACKAGE_ERRORS

    T::Sig::WithoutRuntime.sig {
      params(
        string_or_regex: T.any(Regexp, String),
        # These must define `cask?` and `formula?` methods.
        # Since only one command is typically loaded at a time, this alias is not expected to be available at runtime.
        args:            T.any(Homebrew::Cmd::Desc::Args, Homebrew::Cmd::SearchCmd::Args),
        search_type:     T.nilable(Descriptions::SearchField),
        show_missing:    T::Boolean,
      ).void
    }
    def self.search_descriptions(string_or_regex, args, search_type: nil, show_missing: false)
      require "descriptions"

      search_type ||= Descriptions::SearchField::Description
      both = !args.formula? && !args.cask?

      if args.formula? || both
        ohai "Formulae"
        CacheStoreDatabase.use(:descriptions) do |db|
          cache_store = DescriptionCacheStore.new(T.cast(db, CacheStoreDatabase[String, T.anything]))
          Descriptions.search(string_or_regex, search_type, cache_store).print
        end
      end
      return if !args.cask? && !both

      puts if both

      ohai "Casks"
      CacheStoreDatabase.use(:cask_descriptions) do |db|
        cache_store = CaskDescriptionCacheStore.new(T.cast(db, CacheStoreDatabase[String, T.anything]))
        Descriptions.search(string_or_regex, search_type, cache_store).print(show_missing:)
      end
    end

    sig { params(string_or_regex: T.any(Regexp, String), loadable_only: T::Boolean).returns(T::Array[String]) }
    def self.search_formulae(string_or_regex, loadable_only: false)
      if string_or_regex.is_a?(String) && string_or_regex.match?(HOMEBREW_TAP_FORMULA_REGEX)
        return begin
          Array(format_search_result(Formulary.factory(string_or_regex)))
        rescue *UNLOADABLE_PACKAGE_ERRORS
          loadable_only ? [] : [string_or_regex]
        rescue FormulaUnavailableError
          []
        end
      end

      aliases = Formula.alias_full_names
      names = Formula.full_names + aliases
      results = T.cast(search(names, string_or_regex), T::Array[String]).sort_by do |name|
        base_name, version_str = name.split("@", 2)
        # unversioned formulae sort higher than versioned ones
        [base_name, Version.new(version_str || "0")]
      end

      if string_or_regex.is_a?(String)
        results |= Utils.fuzzy_search_full_names(Formula.full_names, string_or_regex)
      end

      results.filter_map do |name|
        formula = begin
          Formulary.factory(name)
        rescue
          next if aliases.include?(name) || loadable_only

          next name
        end

        # Ignore aliases from results when the full name was also found
        next if aliases.include?(name) && results.include?(formula.full_name)

        format_search_result(formula, name:)
      end
    end

    sig { params(string_or_regex: T.any(Regexp, String), loadable_only: T::Boolean).returns(T::Array[String]) }
    def self.search_casks(string_or_regex, loadable_only: false)
      require "cask/cask_loader"

      if string_or_regex.is_a?(String) && string_or_regex.match?(HOMEBREW_TAP_CASK_REGEX)
        return begin
          Array(format_search_result(Cask::CaskLoader.load(string_or_regex)))
        rescue *UNLOADABLE_PACKAGE_ERRORS
          loadable_only ? [] : [string_or_regex]
        rescue Cask::CaskUnavailableError
          []
        end
      end

      cask_tokens = Tap.flat_map(&:cask_tokens).uniq
      results = T.cast(search(cask_tokens, string_or_regex), T::Array[String])
      if string_or_regex.is_a?(String)
        results |= Utils.fuzzy_search_full_names(cask_tokens, string_or_regex)
      end

      results.sort.filter_map do |name|
        cask = if name.match?(HOMEBREW_TAP_CASK_REGEX)
          Cask::CaskLoader.load(name.to_s)
        else
          Cask::CaskLoader.load_from_name(name.to_s)
        end
        format_search_result(cask)
      rescue *UNLOADABLE_PACKAGE_ERRORS
        name unless loadable_only
      rescue Cask::CaskUnavailableError
        nil
      end.uniq
    end

    sig { params(package: T.any(Formula, Cask::Cask), name: String).returns(T.nilable(String)) }
    def self.format_search_result(package, name: package.full_name)
      return if package.is_a?(Cask::Cask) && ignore_cask?(package)

      installed = package.any_version_installed?(from_tap: true)
      return if package.is_a?(Formula) && !installed && !package.valid_platform?

      pretty_install_status(name, installed:, deprecated: package.deprecated?, disabled: package.disabled?,
                                  incompatible: package.incompatible?)
    end
    private_class_method :format_search_result
  end
end
