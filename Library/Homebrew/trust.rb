# typed: strict
# frozen_string_literal: true

require "env_config"
require "tap"
require "utils"
require "utils/output"
require "trust/store"
require "trust/entries"
require "trust/packages"
require "trust/policy"
require "trust/taps"
require "trust/targets"

module Homebrew
  class InsecureTrustStoreError < RuntimeError; end
  class UntrustedTapError < RuntimeError; end

  module Trust
    extend Utils::Output::Mixin
    extend Store

    SETTING_KEYS = T.let({
      tap:     :trustedtaps,
      formula: :trustedformulae,
      cask:    :trustedcasks,
      command: :trustedcommands,
    }.freeze, T::Hash[Symbol, Symbol])
    private_constant :SETTING_KEYS

    sig { params(type: Symbol, name: T.any(String, Tap)).returns(T::Boolean) }
    def self.trust!(type, name)
      if name.is_a?(Tap)
        raise ArgumentError, "a #{type} trust name must be a String, not a Tap" if type != :tap

        name = name.reference
      end
      key = setting_key(type)
      name = normalise_name(name)
      with_trust_store_lock do
        store = trust_store
        entries = store.fetch(key, [])
        next false if entries.include?(name)

        store[key] = (entries + [name]).sort
        write_trust_store(store)
        true
      end
    end

    sig { params(type: Symbol, name: String).returns(T::Boolean) }
    def self.untrust!(type, name)
      key = setting_key(type)
      name = normalise_name(name)
      entries_to_delete = T.let([name], T::Array[String])
      if type != :tap && ::Utils.full_name?(name) && (tap_name = ::Utils.tap_from_full_name(name))
        tap = Tap.fetch(tap_name)
        entries_to_delete << item_trust_name(type, tap, ::Utils.name_from_full_name(name)) if tap.uses_custom_remote?
      end

      with_trust_store_lock do
        store = trust_store
        entries = store.fetch(key, [])
        removed = T.let(false, T::Boolean)
        entries_to_delete.uniq.each { |entry| removed = true if entries.delete(entry) }
        next false unless removed

        if entries.empty?
          store.delete(key)
        else
          store[key] = entries.sort
        end
        write_trust_store(store)
        true
      end
    end

    sig { params(type: Symbol).void }
    def self.clear!(type)
      with_trust_store_lock do
        store = trust_store
        store.delete(setting_key(type))
        write_trust_store(store)
      end
    end

    # Entries that `replace!` would remove and entries it would add.
    sig {
      params(entries: T::Array[[Symbol, String]]).returns([T::Array[[Symbol, String]], T::Array[[Symbol, String]]])
    }
    def self.replacement_changes(entries)
      current = SETTING_KEYS.keys.flat_map { |type| trusted_entries(type).map { |name| [type, name] } }
      replacement = entries.map { |type, name| [type, normalise_name(name)] }
      [entries_missing_from(replacement, current), entries_missing_from(current, replacement)]
    end

    # A tap can be trusted by name or remote URL, so skip tap entries whose installed taps `others` also trusts.
    sig {
      params(others: T::Array[[Symbol, String]], entries: T::Array[[Symbol, String]])
        .returns(T::Array[[Symbol, String]])
    }
    def self.entries_missing_from(others, entries)
      other_taps = others.filter_map { |type, name| name if type == :tap }
      (entries - others).reject do |type, name|
        next false if type != :tap

        taps = Tap.installed.select { |tap| tap.matches_reference?(name) }
        taps.any? && taps.all? { |tap| other_taps.any? { |other| tap.matches_reference?(other) } }
      end
    end
    private_class_method :entries_missing_from

    sig { params(entries: T::Array[[Symbol, String]]).void }
    def self.replace!(entries)
      store = T.let({}, T::Hash[String, T::Array[String]])
      entries.each do |type, name|
        key = setting_key(type)
        store[key] ||= []
        store.fetch(key) << normalise_name(name)
      end
      store.keys.each do |key|
        store[key] = store.fetch(key).uniq.sort
      end

      with_trust_store_lock do
        write_trust_store(store)
      end
    end
  end
end
