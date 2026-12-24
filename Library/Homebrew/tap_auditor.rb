# typed: strict
# frozen_string_literal: true

require "api/env"
require "utils/text"

require "utils"

module Homebrew
  # Auditor for checking common violations in {Tap}s.
  class TapAuditor
    sig { returns(String) }
    attr_reader :name

    sig { returns(Pathname) }
    attr_reader :path

    sig { returns(T::Array[String]) }
    attr_reader :formula_names

    sig { returns(T::Array[String]) }
    attr_reader :formula_aliases

    sig { returns(T::Hash[String, String]) }
    attr_reader :formula_renames

    sig { returns(T::Array[String]) }
    attr_reader :cask_tokens

    sig { returns(T::Hash[String, String]) }
    attr_reader :cask_renames

    sig { returns(T::Hash[Symbol, T.untyped]) }
    attr_reader :tap_audit_exceptions

    sig { returns(T::Hash[Symbol, T.untyped]) }
    attr_reader :tap_style_exceptions

    sig { returns(T::Array[T::Hash[Symbol, T.untyped]]) }
    attr_reader :problems

    sig { params(tap: Tap, strict: T.nilable(T::Boolean)).void }
    def initialize(tap, strict:)
      @tap                                            = tap
      @name                                           = T.let(tap.name, String)
      @path                                           = T.let(tap.path, Pathname)
      @tap_audit_exceptions                           = T.let(tap.audit_exceptions, T::Hash[Symbol, T.untyped])
      @tap_style_exceptions                           = T.let(tap.style_exceptions, T::Hash[Symbol, T.untyped])
      @tap_synced_versions_formulae                   = T.let(tap.synced_versions_formulae,
                                                              T::Array[T::Array[String]])
      @tap_disabled_new_usr_local_relocation_formulae = T.let(tap.disabled_new_usr_local_relocation_formulae,
                                                              T::Array[String])
      @problems                                       = T.let([], T::Array[T::Hash[Symbol, T.untyped]])
      @cask_tokens                                    = T.let([], T::Array[String])
      @formula_aliases                                = T.let([], T::Array[String])
      @formula_renames                                = T.let({}, T::Hash[String, String])
      @cask_renames                                   = T.let({}, T::Hash[String, String])
      @formula_names                                  = T.let([], T::Array[String])

      Homebrew::API.with_no_api_env do
        tap.clear_cache if Homebrew::EnvConfig.automatically_set_no_install_from_api?

        @formula_renames = tap.formula_renames
        @cask_renames    = tap.cask_renames
        @cask_tokens = tap.cask_tokens.map do |cask_token|
          Utils.name_from_full_name(cask_token)
        end
        @formula_aliases = tap.aliases.map do |formula_alias|
          Utils.name_from_full_name(formula_alias)
        end
        @formula_names = tap.formula_names.map do |formula_name|
          Utils.name_from_full_name(formula_name)
        end
      end
    end

    sig { void }
    def audit
      audit_json_files
      audit_tap_formula_lists
      audit_aliases_renames_duplicates
    end

    sig { void }
    def audit_json_files
      json_patterns = Tap::HOMEBREW_TAP_JSON_FILES.map { |pattern| @path/pattern }
      Pathname.glob(json_patterns).each do |file|
        JSON.parse file.read
      rescue JSON::ParserError
        problem "#{file.to_s.delete_prefix("#{@path}/")} contains invalid JSON"
      end
    end

    sig { params(message: String).void }
    def problem(message)
      @problems << { message:, location: nil, corrected: false }
    end
  end

  require_relative "tap_auditor/formula_lists"
end
