# typed: strict
# frozen_string_literal: true

module Homebrew
  module Trust
    sig { params(name: String).returns(String) }
    def self.normalise_name(name)
      name.downcase
    end

    sig {
      params(
        name: String, type: T.nilable(Symbol), include_existing: T::Boolean, tap_remote: T.nilable(String),
      ).returns([Symbol, String])
    }
    def self.target(name, type: nil, include_existing: false, tap_remote: nil)
      return [type, trust_name(type, name, include_existing:, tap_remote:)] if type

      infer_target(name, include_existing:)
    end

    sig { params(name: String, include_existing: T::Boolean).returns([Symbol, String]) }
    def self.infer_target(name, include_existing:)
      return [:tap, trust_name(:tap, name)] if name.count("/") == 1 || Tap.remote_reference?(name)

      tap_with_name = Tap.with_formula_name(name)
      unless tap_with_name
        raise UsageError,
              "Trust targets must be fully-qualified tap, formula, cask or command names."
      end

      tap, token = tap_with_name
      candidate_types = T.let([], T::Array[Symbol])
      if tap.formula_files_by_name.key?(token) || tap_formula_name(tap, token) != token
        candidate_types << :formula
      end
      candidate_types << :cask if tap.cask_files_by_name.key?(token)
      if tap.command_files.any? { |path| path.basename(path.extname).to_s.delete_prefix("brew-") == token }
        candidate_types << :command
      end
      if include_existing
        full_name = "#{tap.name}/#{token}"
        candidate_types << :formula if trusted?(:formula, full_name)
        candidate_types << :cask if trusted?(:cask, full_name)
        candidate_types << :command if trusted?(:command, full_name)
      end
      candidates = T.let([], T::Array[[Symbol, String]])
      candidate_types.uniq.each do |candidate_type|
        candidates << [candidate_type, trust_name(candidate_type, name, include_existing:)]
      end
      return candidates.fetch(0) if candidates.one?

      raise UsageError, "No formula, cask or command found for #{name}." if candidates.empty?

      raise UsageError, "Ambiguous trust target #{name}. Use `--formula`, `--cask` or `--command`."
    end
    private_class_method :infer_target

    sig { params(name: String, noun: String).returns([Tap, String]) }
    def self.fully_qualified_package_name(name, noun)
      tap_with_name = Tap.with_formula_name(name)
      raise UsageError, "#{noun} must be fully-qualified as <user>/<tap>/<name>." unless tap_with_name

      tap_with_name
    end
    private_class_method :fully_qualified_package_name

    sig { params(path: Pathname).returns(T.nilable(Tap)) }
    def self.tap_from_path(path)
      Tap.from_path(path.realpath) || Tap.from_path(path)
    rescue SystemCallError
      Tap.from_path(path)
    end
    private_class_method :tap_from_path
  end
end
