# typed: strict
# frozen_string_literal: true

require "tab"
require "utils/bottles/formula"
require "utils/bottles/metadata"

module Utils
  # Helper functions for bottles.
  #
  # @api internal
  module Bottles
    # Gets the tag for the running OS.
    #
    # @api internal
    sig { params(tag: T.nilable(T.any(Symbol, Tag))).returns(Tag) }
    def self.tag(tag = nil)
      case tag
      when Symbol
        Tag.from_symbol(tag)
      when Tag
        tag
      else
        return @tag if @tag

        bottle_tag = Tag.new(
          system: HOMEBREW_SYSTEM.downcase.to_sym,
          arch:   HOMEBREW_PROCESSOR.downcase.to_sym,
        )
        @tag = T.let(bottle_tag, T.nilable(Tag))
        bottle_tag
      end
    end

    sig { params(formula: Formula).returns(T::Boolean) }
    def self.built_as?(formula)
      return false unless formula.latest_version_installed?

      tab = Keg.new(formula.latest_installed_prefix).tab
      !!tab.built_as_bottle
    end

    sig { params(formula: Formula, file: Pathname).returns(T::Boolean) }
    def self.file_outdated?(formula, file)
      file = Utils::Path.resolved_path(file)

      filename = file.basename.to_s
      bottle = formula.bottle
      return false unless bottle

      _, bottle_tag, bottle_rebuild = extname_tag_rebuild(filename)
      return false if bottle_tag.blank?

      bottle_tag != bottle.tag.to_s || bottle_rebuild.to_i != bottle.rebuild
    end

    sig { params(filename: String).returns(T::Array[String]) }
    def self.extname_tag_rebuild(filename)
      HOMEBREW_BOTTLES_EXTNAME_REGEX.match(filename).to_a.map(&:to_s)
    end

    sig { returns(String) }
    def self.missing_all_bottle_publish_note
      "publishing without one anyway"
    end

    # Denotes the arch and OS of a bottle.
    class Tag
      @all_archs_regex = T.let(nil, T.nilable(Regexp))

      sig { returns(Symbol) }
      attr_reader :system, :arch

      sig { params(value: Symbol).returns(T.attached_class) }
      def self.from_symbol(value)
        return new(system: :all, arch: :all) if value == :all

        @all_archs_regex ||= begin
          all_archs = Hardware::CPU::ALL_ARCHS.map(&:to_s)
          /
            ^(?:(?<arch>#{Regexp.union(all_archs)})_)?
            (?<system>[\w.]+)$
          /x
        end
        match = @all_archs_regex.match(value.to_s)
        system = match[:system] if match
        raise ArgumentError, "Invalid bottle tag symbol" if match.nil? || system.nil?

        arch = match[:arch]&.to_sym || :x86_64
        new(system: system.to_sym, arch:)
      end

      sig { params(arg: T.nilable(Symbol), os: Symbol, arch: Symbol).returns(T.attached_class) }
      def self.from_arg(arg, os:, arch:)
        if arg
          from_symbol(arg)
        else
          new(system: os, arch:)
        end
      end

      sig { params(system: Symbol, arch: Symbol).void }
      def initialize(system:, arch:)
        @system = system
        @arch = arch
      end

      sig { override.params(other: BasicObject).returns(T::Boolean) }
      def ==(other)
        case other
        when Symbol
          to_sym == other
        when self.class
          system == other.system && standardized_arch == other.standardized_arch
        else false
        end
      end

      sig { override.params(other: BasicObject).returns(T::Boolean) }
      def eql?(other)
        case other
        when self.class
          self == other
        else false
        end
      end

      sig { override.returns(Integer) }
      def hash
        [system, standardized_arch].hash
      end

      sig { returns(Symbol) }
      def standardized_arch
        return :x86_64 if [:x86_64, :intel].include? arch
        return :arm64 if [:arm64, :arm, :aarch64].include? arch

        arch
      end

      sig { returns(Symbol) }
      def to_sym
        arch_to_symbol(standardized_arch)
      end

      sig { override.returns(String) }
      def to_s
        to_sym.to_s
      end

      sig { returns(Symbol) }
      def to_unstandardized_sym
        # Never allow these generic names
        return to_sym if [:intel, :arm].include? arch

        # Backwards compatibility with older bottle names
        arch_to_symbol(arch)
      end

      sig { returns(MacOSVersion) }
      def to_macos_version
        @to_macos_version ||= T.let(MacOSVersion.from_symbol(system), T.nilable(MacOSVersion))
      end

      sig { returns(T::Boolean) }
      def linux?
        system == :linux
      end

      sig { returns(T::Boolean) }
      def macos?
        MacOSVersion::SYMBOLS.key?(system)
      end

      sig { returns(String) }
      def default_prefix
        prefix = if linux?
          HOMEBREW_LINUX_DEFAULT_PREFIX
        elsif standardized_arch == :arm64
          HOMEBREW_MACOS_ARM_DEFAULT_PREFIX
        else
          HOMEBREW_DEFAULT_PREFIX
        end
        raise "No default prefix is known for #{self}: HOMEBREW_*_DEFAULT_PREFIX is unset" if prefix.nil?

        prefix
      end

      sig { returns(String) }
      def default_cellar
        if linux?
          Homebrew::DEFAULT_LINUX_CELLAR
        elsif standardized_arch == :arm64
          Homebrew::DEFAULT_MACOS_ARM_CELLAR
        else
          Homebrew::DEFAULT_MACOS_CELLAR
        end
      end

      sig { returns(T.nilable(String)) }
      def padded_prefix
        if linux?
          case standardized_arch
          when :arm64 then Homebrew::LINUX_ARM64_BOTTLE_PREFIX
          when :x86_64 then Homebrew::LINUX_X86_64_BOTTLE_PREFIX
          end
        elsif macos? && standardized_arch == :arm64
          Homebrew::MACOS_ARM64_BOTTLE_PREFIX
        end
      end

      private

      sig { params(arch: Symbol).returns(Symbol) }
      def arch_to_symbol(arch)
        if system == :all && arch == :all
          :all
        elsif macos? && standardized_arch == :x86_64
          system
        else
          :"#{arch}_#{system}"
        end
      end
    end

    # The specification for a specific tag
    class TagSpecification
      sig { returns(Utils::Bottles::Tag) }
      attr_reader :tag

      sig { returns(Checksum) }
      attr_reader :checksum

      sig { returns(T.any(Symbol, String)) }
      attr_reader :cellar

      # The checksum of this bottle's own GitHub Packages manifest.
      sig { returns(T.nilable(Checksum)) }
      attr_reader :manifest_checksum

      sig {
        params(tag: Utils::Bottles::Tag, checksum: Checksum, cellar: T.any(Symbol, String),
               manifest_checksum: T.nilable(Checksum)).void
      }
      def initialize(tag:, checksum:, cellar:, manifest_checksum: nil)
        @tag = tag
        @checksum = checksum
        @cellar = cellar
        @manifest_checksum = manifest_checksum
      end

      sig { override.params(other: BasicObject).returns(T::Boolean) }
      def ==(other)
        case other
        when self.class
          tag == other.tag && checksum == other.checksum && cellar == other.cellar &&
            manifest_checksum == other.manifest_checksum
        else false
        end
      end
      alias eql? ==
    end

    # Collector for bottle specifications.
    class Collector
      sig { void }
      def initialize
        @tag_specs = T.let({}, T::Hash[Utils::Bottles::Tag, Utils::Bottles::TagSpecification])
      end

      sig { returns(T::Array[Utils::Bottles::Tag]) }
      def tags
        @tag_specs.keys
      end

      sig { override.params(other: BasicObject).returns(T::Boolean) }
      def ==(other)
        case other
        when self.class
          @tag_specs == other.tag_specs
        else false
        end
      end
      alias eql? ==

      sig {
        params(tag: Utils::Bottles::Tag, checksum: Checksum, cellar: T.any(Symbol, String),
               manifest_checksum: T.nilable(Checksum)).void
      }
      def add(tag, checksum:, cellar:, manifest_checksum: nil)
        spec = Utils::Bottles::TagSpecification.new(tag:, checksum:, cellar:, manifest_checksum:)
        @tag_specs[tag] = spec
      end

      sig { params(tag: Utils::Bottles::Tag, no_older_versions: T::Boolean).returns(T::Boolean) }
      def tag?(tag, no_older_versions: false)
        tag = find_matching_tag(tag, no_older_versions:)
        tag.present?
      end

      sig { params(block: T.proc.params(tag: Utils::Bottles::Tag).void).void }
      def each_tag(&block)
        @tag_specs.each_key(&block)
      end

      sig {
        params(tag: Utils::Bottles::Tag, no_older_versions: T::Boolean)
          .returns(T.nilable(Utils::Bottles::TagSpecification))
      }
      def specification_for(tag, no_older_versions: false)
        tag = find_matching_tag(tag, no_older_versions:)
        @tag_specs[tag] if tag
      end

      sig { params(tag: Utils::Bottles::Tag, no_older_versions: T::Boolean).returns(T.nilable(Utils::Bottles::Tag)) }
      def find_matching_tag(tag, no_older_versions: false)
        if @tag_specs.key?(tag)
          tag
        else
          all = Tag.from_symbol(:all)
          all if @tag_specs.key?(all)
        end
      end

      protected

      sig { returns(T::Hash[Utils::Bottles::Tag, Utils::Bottles::TagSpecification]) }
      attr_reader :tag_specs
    end
  end
end

require "extend/os/bottles"
