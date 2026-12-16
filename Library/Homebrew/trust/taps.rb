# typed: strict
# frozen_string_literal: true

module Homebrew
  module Trust
    sig { params(name: String, remote: T.nilable(String)).returns(T::Boolean) }
    def self.invalidate_tap_references!(name, remote: nil)
      name = normalise_name(name)
      references = [name]
      references << normalise_name(remote) if remote.present?
      if remote.present? && (remote_reference = Tap.remote_to_reference(remote))
        references << normalise_name(remote_reference)
      end
      references.uniq!

      with_trust_store_lock do
        store = trust_store
        changed = T.let(false, T::Boolean)
        store.keys.each do |key|
          entries = store.fetch(key)
          filtered_entries = entries.reject do |entry|
            references.include?(entry) || entry.start_with?("#{name}/")
          end
          next if filtered_entries == entries

          changed = true
          if filtered_entries.empty?
            store.delete(key)
          else
            store[key] = filtered_entries.sort
          end
        end
        write_trust_store(store) if changed
        changed
      end
    end

    sig { params(names: T::Array[String], type: T.nilable(Symbol), ask: T::Boolean).void }
    def self.trust_fully_qualified_items!(names, type: nil, ask: false)
      names.each do |name|
        next unless (tap_with_name = Tap.with_formula_name(name))

        tap, item_name = tap_with_name
        next if tap.implicitly_trusted?

        formula_name = if type == :cask
          item_name
        else
          tap_formula_name(tap, item_name)
        end
        types = if type == :formula
          tap.formula_files_by_name.key?(formula_name) ? [:formula] : []
        elsif type == :cask
          tap.cask_files_by_name.key?(item_name) ? [:cask] : []
        elsif tap.formula_files_by_name.key?(formula_name)
          [:formula]
        elsif tap.cask_files_by_name.key?(item_name)
          [:cask]
        else
          []
        end
        types.each do |item_type|
          if item_type == :formula && formula_name != item_name &&
             trusted?(:formula, "#{tap.name}/#{formula_name}")
            next
          end

          full_name = "#{tap.name}/#{item_name}"
          entry = trust_name(item_type, name)
          if ask && !trusted?(item_type, full_name)
            require "ask"

            Ask.confirm?(action:  "trust change",
                         message: "Homebrew will trust and load this #{item_type}.\n  #{entry}")
          end
          if trust!(item_type, entry)
            $stderr.ohai "Trusted #{item_type} #{full_name}"
          end
        end
      rescue Tap::InvalidNameError
        nil
      end
    end

    sig { returns(T::Array[Tap]) }
    def self.untrusted_taps
      Tap.installed.reject(&:official?).reject { |tap| trusted_tap?(tap) }.sort_by(&:name)
    end

    sig { returns(T::Array[Tap]) }
    def self.wholly_untrusted_taps
      untrusted_taps.reject { |tap| partially_trusted_tap?(tap) }
    end

    sig { params(tap: Tap).returns(T::Boolean) }
    def self.partially_trusted_tap?(tap)
      trusted_entry_prefix?(:formula, tap) ||
        trusted_entry_prefix?(:cask, tap) ||
        trusted_entry_prefix?(:command, tap)
    end
    private_class_method :partially_trusted_tap?
  end
end
