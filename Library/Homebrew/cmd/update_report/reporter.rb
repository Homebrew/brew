# typed: strict
# frozen_string_literal: true

require "utils/output"

require "trust"

class Reporter
  include Utils::Output::Mixin

  Report = T.type_alias do
    {
      A:  T::Array[String],
      AC: T::Array[String],
      D:  T::Array[String],
      DC: T::Array[String],
      M:  T::Array[String],
      MC: T::Array[String],
      R:  T::Array[[String, String]],
      RC: T::Array[[String, String]],
      T:  T::Array[String],
    }
  end

  REVISION_REGEX = /\A\h{40}(\h{24})?\z/

  class ReporterRevisionUnsetError < RuntimeError
    sig { params(var_name: String).void }
    def initialize(var_name)
      super "#{var_name} is unset!"
    end
  end

  class ReporterRevisionInvalidError < RuntimeError
    sig { params(var_name: String).void }
    def initialize(var_name)
      super "#{var_name} is not a Git revision!"
    end
  end

  sig {
    params(tap: Tap, api_names_txt: T.nilable(Pathname), api_names_before_txt: T.nilable(Pathname),
           api_dir_prefix: T.nilable(Pathname)).void
  }
  def initialize(tap, api_names_txt: nil, api_names_before_txt: nil, api_dir_prefix: nil)
    @tap = tap

    # API and Git updates need different state here but share all the #report logic.
    if installed_from_api?(api_names_txt, api_names_before_txt, api_dir_prefix)
      @api_names_txt = T.let(api_names_txt, T.nilable(Pathname))
      @api_names_before_txt = T.let(api_names_before_txt, T.nilable(Pathname))
      @api_dir_prefix = T.let(api_dir_prefix, T.nilable(Pathname))
    else
      initial_revision_var = "HOMEBREW_UPDATE_BEFORE#{tap.repository_var_suffix}"
      @initial_revision = T.let(ENV[initial_revision_var].to_s, String)
      raise ReporterRevisionUnsetError, initial_revision_var if @initial_revision.empty?
      raise ReporterRevisionInvalidError, initial_revision_var unless @initial_revision.match?(REVISION_REGEX)

      current_revision_var = "HOMEBREW_UPDATE_AFTER#{tap.repository_var_suffix}"
      @current_revision = T.let(ENV[current_revision_var].to_s, String)
      raise ReporterRevisionUnsetError, current_revision_var if @current_revision.empty?
      raise ReporterRevisionInvalidError, current_revision_var unless @current_revision.match?(REVISION_REGEX)
    end

    @report = T.let(nil, T.nilable(Report))
  end

  sig { returns(T::Boolean) }
  def updated?
    if installed_from_api?
      diff.present?
    else
      initial_revision != current_revision
    end
  end

  private

  sig { params(deleted: T::Array[String], added: T::Array[String], old_name: String, new_name: String).void }
  def record_rename(deleted, added, old_name, new_name)
    deleted << old_name
    added << new_name
  end

  sig { returns(Tap) }
  attr_reader :tap

  sig { returns(String) }
  attr_reader :initial_revision

  sig { returns(String) }
  attr_reader :current_revision

  sig { returns(T.nilable(Pathname)) }
  attr_reader :api_names_txt

  sig { returns(T.nilable(Pathname)) }
  attr_reader :api_names_before_txt

  sig { returns(T.nilable(Pathname)) }
  attr_reader :api_dir_prefix

  sig {
    params(api_names_txt: T.nilable(Pathname), api_names_before_txt: T.nilable(Pathname),
           api_dir_prefix: T.nilable(Pathname)).returns(T::Boolean)
  }
  def installed_from_api?(api_names_txt = @api_names_txt, api_names_before_txt = @api_names_before_txt,
                          api_dir_prefix = @api_dir_prefix)
    !api_names_txt.nil? && !api_names_before_txt.nil? && !api_dir_prefix.nil?
  end
end

require_relative "reporter/changes"
require_relative "reporter/tap_migrations"
require_relative "reporter/migration"
