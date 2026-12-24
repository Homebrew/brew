# typed: strict
# frozen_string_literal: true

require "utils/repology"
require "vulns/cached_feed"

module Homebrew
  module Vulns
    # Reader for the Repology-derived formula → distro-package index published
    # by Homebrew/advisory-database (`data/repology.json`, built by that
    # repository's `RepologyIndex` via `rake repology:build`).
    #
    # The index maps each formula name to its source-package names in
    # OSV.dev-covered distro ecosystems so {Vulns::Match} can query those
    # ecosystems' advisories. {.lookup} provides a live single-project API
    # fallback for formulae the published index doesn't yet cover.
    class Repology < CachedFeed
      DATA_URL = "https://raw.githubusercontent.com/Homebrew/advisory-database/" \
                 "main/data/repology.json"

      sig { override.returns(String) }
      def self.data_url = DATA_URL

      sig { override.returns(String) }
      def self.cache_filename = "repology.json"

      sig { override.returns(Integer) }
      def self.default_max_age = 7 * 86_400

      DistroMap = T.type_alias { T::Hash[String, T::Array[String]] }

      sig { params(name: String).returns(String) }
      def self.base_name(name) = name.sub(/@.+\z/, "")

      sig { override.params(data: T.anything).void }
      def initialize(data)
        super
        raise Error, "Repology index is not a JSON object" unless (top = as_hash(data))
        raise Error, "Repology index missing 'formulae' key" unless (formulae = as_hash(top["formulae"]))

        @formulae = T.let(formulae, T::Hash[String, T.untyped])
        resolved_meta = as_hash(top["meta"]) || {}
        @meta = T.let(resolved_meta, T::Hash[String, T.untyped])
      end

      sig { returns(T::Hash[String, T.untyped]) }
      attr_reader :meta

      sig { returns(T::Array[String]) }
      def formulae
        @formulae.keys
      end

      # Returns `{osv_ecosystem => [srcname, ...]}` for `formula_name`, or an
      # empty hash if the index has no entry. The index is keyed on the
      # Homebrew formula name as Repology records it, so `@`-versioned
      # variants (`postgresql@16`) are looked up under their base name too.
      sig { params(formula_name: String).returns(DistroMap) }
      def distro_packages_for(formula_name)
        entry = @formulae[formula_name] || @formulae[self.class.base_name(formula_name)]
        return {} unless entry.is_a?(Hash)

        entry.filter_map do |eco, names|
          next unless eco.is_a?(String)

          list = Array(names).grep(String)
          [eco, list.freeze] if list.any?
        end.to_h.freeze
      end

      # Repology repo-name prefix => `{ecosystem:, name_field:}`. Kept in step
      # with `RepologyIndex::OSV_DISTROS` in Homebrew/advisory-database; only
      # the fields {.distil} needs are duplicated here.
      OSV_DISTROS = T.let(
        {
          "debian_"             => { ecosystem: "Debian" },
          "ubuntu_"             => { ecosystem: "Ubuntu" },
          "alpine_"             => { ecosystem: "Alpine" },
          "opensuse_leap_"      => { ecosystem: "openSUSE" },
          "opensuse_tumbleweed" => { ecosystem: "openSUSE" },
          "rocky_"              => { ecosystem: "Rocky Linux" },
          "almalinux_"          => { ecosystem: "AlmaLinux" },
          "mageia_"             => { ecosystem: "Mageia" },
          "openeuler_"          => { ecosystem: "openEuler" },
          "ubi_"                => { ecosystem: "Red Hat" },
          "freebsd"             => { ecosystem: "FreeBSD", name_field: "binname" },
        }.freeze,
        T::Hash[String, { ecosystem: String, name_field: T.nilable(String) }],
      )
      private_constant :OSV_DISTROS

      # Kept in step with `RepologyIndex::PREFERRED_STATUSES`.
      PREFERRED_STATUSES = %w[newest outdated devel unique noscheme].freeze
      private_constant :PREFERRED_STATUSES
    end

    require_relative "repology/project"
  end
end
