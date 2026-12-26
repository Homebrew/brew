# typed: strict
# frozen_string_literal: true

require "utils/text"

require "deprecate_disable"
require "formula_versions"
require "formula_name_cask_token_auditor"
require "livecheck/livecheck"
require "resource_auditor"
require "utils"
require "utils/shared_audits"
require "utils/output"
require "utils/git"
require "style"
require "tap_auditor"

module Homebrew
  # Auditor for checking common violations in {Formula}e.
  class FormulaAuditor
    include FormulaCellarChecks
    include Utils::Curl
    include Utils::Output::Mixin

    @aliases = T.let(nil, T.nilable(T::Array[String]))

    sig { override.returns(Formula) }
    attr_reader :formula

    sig { returns(T::Array[T::Hash[Symbol, T.untyped]]) }
    attr_reader :problems

    sig { returns(T::Array[T::Hash[Symbol, T.untyped]]) }
    attr_reader :new_formula_problems

    sig {
      params(
        formula:             Formula,
        new_formula:         T::Boolean,
        strict:              T::Boolean,
        online:              T::Boolean,
        git:                 T::Boolean,
        only:                T.nilable(T::Array[String]),
        except:              T.nilable(T::Array[String]),
        style_offenses:      T.nilable(T::Array[Style::Offense]),
        core_tap:            T::Boolean,
        tap_audit:           T::Boolean,
        spdx_license_data:   T.nilable(T::Hash[String, T.untyped]),
        spdx_exception_data: T.nilable(T::Hash[String, T.untyped]),
      ).void
    }
    def initialize(formula, new_formula: false, strict: false, online: false, git: false,
                   only: nil, except: nil, style_offenses: nil, core_tap: false, tap_audit: false,
                   spdx_license_data: nil, spdx_exception_data: nil)
      @formula = formula
      @versioned_formula = T.let(formula.versioned_formula?, T::Boolean)
      @new_formula_inclusive = new_formula
      @new_formula = new_formula && !@versioned_formula
      @strict = strict
      @online = online
      @git = git
      @only = only
      @except = except
      # Accept precomputed style offense results, for efficiency
      @style_offenses = style_offenses
      # Allow the formula tap to be set as homebrew/core, for testing purposes
      @core_tap = core_tap
      @core_tap = true if formula.tap&.core_tap?
      @problems = T.let([], T::Array[T::Hash[Symbol, T.untyped]])
      @new_formula_problems = T.let([], T::Array[T::Hash[Symbol, T.untyped]])
      @specs = T.let([formula.stable, formula.head].compact, T::Array[SoftwareSpec])
      @spdx_license_data = spdx_license_data
      @spdx_exception_data = spdx_exception_data
      @tap_audit = tap_audit
      @committed_version_info_cache = T.let({}, T::Hash[String, T.untyped])
    end

    sig { override.params(output: T.nilable(String)).void }
    def problem_if_output(output)
      problem(output) if output
    end

    sig { void }
    def audit
      only_audits = @only
      except_audits = @except

      methods.map(&:to_s).grep(/^audit_/).each do |audit_method_name|
        name = audit_method_name.delete_prefix("audit_")
        next if only_audits&.exclude?(name)
        next if except_audits&.include?(name)

        send(audit_method_name)
      end
    end

    private

    sig {
      params(resource: T.any(Resource, SoftwareSpec), spec_name: Symbol, label: String, except: T.nilable(T::Array[String]))
        .void
    }
    def audit_spec_resource(resource, spec_name, label, except)
      ra = ResourceAuditor.new(
        resource, spec_name,
        online: @online, strict: @strict, only: @only, except:, core_tap: @core_tap,
        use_homebrew_curl: resource.using == :homebrew_curl
      ).audit
      ra.problems.each { |message| problem "#{label}: #{message}" }
    end

    sig { params(message: String, location: T.nilable(Homebrew::SourceLocation), corrected: T::Boolean).void }
    def problem(message, location: nil, corrected: false)
      @problems << { message:, location:, corrected: }
    end

    sig { params(message: String, location: T.nilable(Homebrew::SourceLocation), corrected: T::Boolean).void }
    def new_formula_problem(message, location: nil, corrected: false)
      @new_formula_problems << { message:, location:, corrected: }
    end

    sig { params(formula: Formula).returns(T::Boolean) }
    def head_only?(formula)
      !!formula.head && formula.stable.nil?
    end
  end

  require_relative "formula_auditor/files"
  require_relative "formula_auditor/naming"
  require_relative "formula_auditor/licenses"
  require_relative "formula_auditor/dependencies"
  require_relative "formula_auditor/dependency_checks"
  require_relative "formula_auditor/conflicts"
  require_relative "formula_auditor/homepage"
  require_relative "formula_auditor/repositories"
  require_relative "formula_auditor/specs"
  require_relative "formula_auditor/revision"
  require_relative "formula_auditor/compatibility"
  require_relative "formula_auditor/history"
end
