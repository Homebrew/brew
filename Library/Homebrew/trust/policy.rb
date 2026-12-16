# typed: strict
# frozen_string_literal: true

module Homebrew
  module Trust
    sig { params(type: Symbol, name: String).returns(T::Boolean) }
    def self.trusted?(type, name)
      name = normalise_name(name)
      entries = trusted_entries(type)
      return true if entries.include?(name)

      if type == :tap
        return false if Tap.remote_reference?(name)

        return explicitly_trusted_tap?(Tap.fetch(name))
      end
      return false unless (tap_name = ::Utils.tap_from_full_name(name))

      tap = Tap.fetch(tap_name)
      return true if trusted_tap?(tap)

      item_name = normalise_name(::Utils.name_from_full_name(name))
      return true if entries.include?(item_trust_name(type, tap, item_name))
      return false unless tap.uses_custom_remote?

      entries.any? do |entry|
        next false unless entry.end_with?("/#{item_name}")

        Tap.same_remote?(entry.delete_suffix("/#{item_name}"), tap.remote)
      end
    rescue Tap::InvalidNameError
      false
    end

    sig { params(tap: Tap).returns(T::Boolean) }
    def self.trusted_tap?(tap)
      tap.implicitly_trusted? || explicitly_trusted_tap?(tap)
    end

    # Whether the tap appears in the trust list, ignoring any implicit official-tap trust. The
    # entries may be `user/repository` names or remote URLs, so match via {Tap#matches_reference?}.
    sig { params(tap: Tap).returns(T::Boolean) }
    def self.explicitly_trusted_tap?(tap)
      trusted_entries(:tap).any? { |reference| tap.matches_reference?(reference) }
    end

    # Show the original request when a dry run would need more trust to resolve it.
    sig { params(names: T::Array[String]).void }
    def self.print_incomplete_plan(names)
      ohai "Requested packages (full plan requires trust)", *names
    end

    # An interactive install can ask for trust before reading formula-specific options.
    sig {
      type_parameters(:U).params(name:  String, ask: T::Boolean,
                                 block: T.proc.returns(T.type_parameter(:U))).returns(T.type_parameter(:U))
    }
    def self.with_formula_options(name, ask: false, &block)
      require "ask"

      previous = Thread.current[:homebrew_formula_options_name]
      ask &&= Ask.interactive?
      Thread.current[:homebrew_formula_options_name] = ask ? nil : name.downcase
      if ask && !trusted?(:formula, name)
        trust_fully_qualified_items!([name], type: :formula, ask: true)
      end
      yield
    ensure
      Thread.current[:homebrew_formula_options_name] = previous
    end

    sig { params(type: Symbol, full_name: String, tap: Tap).returns(T::Boolean) }
    def self.explicitly_allowed?(type, full_name, tap)
      return false if type != :formula
      return false unless %w[install reinstall upgrade].include?(Homebrew.running_command)
      return false if Thread.current[:homebrew_formula_options_name] != full_name.downcase

      name = ::Utils.name_from_full_name(full_name).downcase
      tap.formula_files_by_name.key?(name) && tap_formula_name(tap, name) == name
    end
    private_class_method :explicitly_allowed?

    sig { params(type: Symbol, name: String, tap: Tap).void }
    def self.raise_untrusted!(type, name, tap)
      raise UntrustedTapError, "Refusing to load #{type} #{name} from untrusted tap #{tap.name}.\n" \
                               "Run `brew trust --#{type} #{name}` or `brew trust #{tap.name}` to trust it."
    end
    private_class_method :raise_untrusted!
  end
end
