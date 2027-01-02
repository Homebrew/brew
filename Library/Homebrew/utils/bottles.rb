# typed: strict
# frozen_string_literal: true

require "tab"
require "package_json"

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

    # A platform tag identifies the build prefix for in-place patching.
    sig { params(tags: T::Array[T::Hash[String, Object]]).returns(T::Boolean) }
    def self.mergeable_as_all?(tags)
      return false if tags.size < 2

      tags.each do |tag|
        return false if tag["cellar"] == BottleSpecification::ANY_SHORTER_CELLAR.to_s

        tab = tag["tab"]
        return false if tab.is_a?(Hash) && tab["padded_prefix"] == true
      end

      tags.uniq { |tag| [tag["cellar"], tag["sha256"]] }.one?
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

    # Strip bottle declarations from the copy of a formula saved in a keg or extracted from a tap.
    sig { params(source: String, class_name: String, json: T::Boolean).returns(String) }
    def self.without_bottle_stanza(source, class_name, json: false)
      return JSON.pretty_generate(Homebrew::PackageJSON.decode(source, jsonc: true).except("bottle")) << "\n" if json
      return source unless source.include?("bottle")

      require "on_system"
      require "prism"
      require "utils/ruby"

      parsed = Prism.parse(source)
      return source unless parsed.success?

      class_bodies = parsed.value.statements.body.grep(Prism::ClassNode).filter_map do |definition|
        definition.body if definition.constant_path.slice == class_name
      end

      nodes = T.let(class_bodies, T::Array[Prism::Node])
      edits = T.let({}, T::Hash[Prism::Location, T.nilable(String)])
      collect_bottle_edits(nodes, edits)
      Utils::Ruby.replace_statements(source, parsed.value, edits, remove_blank_line: true)
    end

    sig { params(nodes: T::Array[Prism::Node], edits: T::Hash[Prism::Location, T.nilable(String)]).void }
    private_class_method def self.collect_bottle_edits(nodes, edits)
      while (node = nodes.pop)
        if bottle_declaration?(node)
          edits[node.location] = nil
          next
        end

        if (operands = bottle_expression_operands(node))
          operands.each do |operand|
            if bottle_declaration?(operand)
              edits[operand.location] = "nil"
            else
              nodes << operand
            end
          end
          next
        end

        case node
        when Prism::StatementsNode, Prism::ParenthesesNode, Prism::ElseNode,
             Prism::BeginNode, Prism::EnsureNode
          nodes.concat(node.compact_child_nodes)
        when Prism::IfNode, Prism::RescueNode
          nodes.concat([node.statements, node.subsequent].compact)
        when Prism::UnlessNode
          nodes.concat([node.statements, node.else_clause].compact)
        when Prism::CaseNode, Prism::CaseMatchNode
          nodes.concat([*node.conditions, node.else_clause].compact)
        when Prism::WhenNode, Prism::InNode, Prism::ForNode, Prism::WhileNode, Prism::UntilNode
          statements = node.statements
          nodes << statements if statements
        when Prism::CallNode
          next if node.receiver

          if node.name == :stable || OnSystem::BLOCK_NAMES.include?(node.name)
            block = node.block
            nodes.concat(block.compact_child_nodes) if block.is_a?(Prism::BlockNode)
          end
        end
      end
    end

    sig { params(node: Prism::Node).returns(T.nilable(T::Array[Prism::Node])) }
    def self.bottle_expression_operands(node)
      case node
      when Prism::AndNode, Prism::OrNode then [node.right]
      when Prism::RescueModifierNode then [node.expression, node.rescue_expression]
      when Prism::IfNode
        [node.statements, node.subsequent&.statements].compact.flat_map(&:body) if node.then_keyword == "?"
      end
    end
    private_class_method :bottle_expression_operands

    # Load only the installed tap formula named by bottle metadata.
    sig { params(name: String, path: String).returns(Formula) }
    def self.formula_from_bottle_metadata(name, path)
      tap, formula_name = Tap.with_formula_name(name) || [CoreTap.instance, name]
      metadata_path = Pathname(path)
      error = "Bottle metadata for #{name} must reference its installed tap formula."
      raise UsageError, error if metadata_path.each_filename.include?("..")

      formula_path = Utils::Path.tap_package_path(HOMEBREW_REPOSITORY/metadata_path, :formula)
      raise UsageError, error if !formula_path || Tap.from_path(formula_path) != tap

      real_path = formula_path.realpath
      if formula_path.stem != formula_name || real_path.basename != formula_path.basename ||
         real_path.ascend.exclude?(tap.path.realpath)
        raise UsageError, error
      end

      Formulary.from_path(formula_path)
    rescue Errno::ENOENT, Errno::ELOOP
      raise UsageError, error
    end

    sig { params(node: Prism::Node).returns(T::Boolean) }
    def self.bottle_declaration?(node)
      return bottle_declaration?(node.expression) if node.is_a?(Prism::RescueModifierNode)

      node.is_a?(Prism::CallNode) && node.receiver.nil? && node.name == :bottle &&
        (!node.block.nil? || node.arguments&.arguments&.first.is_a?(Prism::SymbolNode))
    end
    private_class_method :bottle_declaration?

    sig { params(bottle_file: Pathname).returns(T.nilable(String)) }
    def self.receipt_path(bottle_file)
      bottle_file_list(bottle_file).find do |line|
        %r{.+/.+/INSTALL_RECEIPT.json}.match?(line)
      end
    end

    sig { params(bottle_file: Pathname, file_path: String).returns(String) }
    def self.file_from_bottle(bottle_file, file_path)
      Utils.popen_read("tar", "--extract", "--to-stdout", "--file", bottle_file, file_path)
    end

    sig { params(bottle_file: Pathname).returns([String, String]) }
    def self.resolve_formula_names(bottle_file)
      name = bottle_file_list(bottle_file).first.to_s.split("/").fetch(0)
      tap = if (receipt_file_path = receipt_path(bottle_file))
        receipt_file = file_from_bottle(bottle_file, receipt_file_path)
        Tab.from_file_content(receipt_file, "#{bottle_file}/#{receipt_file_path}").tap
      else
        bottle_json_entry(bottle_file, name)&.first
      end

      [name, tap ? "#{tap}/#{name}" : name]
    end

    sig {
      params(bottle_file: Pathname, name: String)
        .returns(T.nilable([T.nilable(Tap), T.nilable(T::Hash[String, T.anything])]))
    }
    def self.bottle_json_entry(bottle_file, name)
      json_path = bottle_file.sub(/\.(?:\d+\.)?tar\.gz$/, ".json")
      return unless json_path.exist?
      return unless (contents = json_path.read.presence)
      return unless (metadata = JSON.parse(contents)).is_a?(Hash)

      matches = metadata.select { |key, _| Utils.name_from_full_name(key) == name }
      return unless matches.one?

      full_name, entry = matches.first
      return unless entry.is_a?(Hash)

      # Core formulae have an unqualified key in the bottle JSON.
      tap = if full_name == name
        path = entry.dig("formula", "path")
        CoreTap.instance if path.is_a?(String) && Tap.from_path(HOMEBREW_REPOSITORY/path)&.core_tap?
      else
        Tap.with_formula_name(full_name)&.first
      end

      _, tag, = extname_tag_rebuild(bottle_file.to_s)
      attributes = entry.dig("bottle", "tags", tag, "tab")
      if attributes.is_a?(Hash)
        cellar = entry.dig("bottle", "cellar")
        attributes["bottle_relocatable"] = BottleSpecification::RELOCATABLE_CELLARS.any? { it.to_s == cellar }
      end
      [tap, attributes]
    end
    private_class_method :bottle_json_entry

    sig { params(bottle_file: Pathname).returns(PkgVersion) }
    def self.resolve_version(bottle_file)
      version = bottle_file_list(bottle_file).first.to_s.split("/").fetch(1)
      PkgVersion.parse(version)
    end

    sig { params(bottle_file: Pathname, name: String).returns(String) }
    def self.formula_path(bottle_file, name:)
      base = "#{name}/#{resolve_version(bottle_file)}/.brew/#{name}"
      %W[#{base}.json #{base}.jsonc].find { bottle_file_list(bottle_file).include?(it) } || "#{base}.rb"
    end

    sig { params(bottle_file: Pathname, name: String).returns(String) }
    def self.formula_contents(bottle_file, name: resolve_formula_names(bottle_file)[0])
      formula_path = self.formula_path(bottle_file, name:)
      contents = file_from_bottle(bottle_file, formula_path)
      raise BottleFormulaUnavailableError.new(bottle_file, formula_path) unless $CHILD_STATUS.success?

      contents
    end

    sig {
      params(root_url: String, name: String, checksum: T.any(Checksum, String),
             filename: T.nilable(Bottle::Filename)).returns(T.nilable(T.any([String, T.nilable(String)], String)))
    }
    def self.path_resolved_basename(root_url, name, checksum, filename)
      if root_url.match?(GitHubPackages::URL_REGEX)
        image_name = GitHubPackages.image_formula_name(name)
        ["#{image_name}/blobs/sha256:#{checksum}", filename&.github_packages]
      else
        filename&.url_encode
      end
    end

    sig { params(formula: Formula).returns(Tab) }
    def self.load_tab(formula)
      keg = Keg.new(formula.prefix)
      tabfile = keg/AbstractTab::FILENAME
      bottle_file = formula.local_bottle_path

      if bottle_file.nil? && (tab_attributes = formula.bottle_tab_attributes.presence)
        tab = Tab.from_file_content(tab_attributes.to_json, tabfile)
        # Annotations are not covered by the bottle checksum, so derive the build prefix from
        # trusted sources: this tag's padded prefix, or the prefix the formula's cellar implies.
        tab.built_prefix = if tab.padded_prefix
          Utils::Bottles.tag.padded_prefix
        else
          cellar = formula.bottle_specification.tag_to_cellar
          Pathname(cellar.to_s).parent.to_s if cellar.is_a?(String)
        end
        return tab if tab.built_on&.[]("os") == HOMEBREW_SYSTEM
      elsif bottle_file && !tabfile.exist? && (entry = bottle_json_entry(bottle_file, formula.name))
        tap, attributes = entry
        return Tab.from_file_content(attributes.to_json, tabfile) if attributes && tap == formula.tap
      end

      tab ||= keg.tab
      # Let FormulaInstaller scan for undeclared dependencies after relocation to avoid caching placeholder paths.
      dependencies = formula.runtime_dependencies(read_from_tab: false, undeclared: false)
      tab.runtime_dependencies = Tab.runtime_deps_hash(formula, dependencies)
      tab
    end

    sig { params(bottle_file: Pathname).returns(T::Array[String]) }
    def self.bottle_file_list(bottle_file)
      @bottle_file_list ||= T.let({}, T.nilable(T::Hash[Pathname, T::Array[String]]))
      @bottle_file_list[bottle_file] ||= Utils.popen_read("tar", "--list", "--file", bottle_file)
                                              .lines
                                              .map(&:chomp)
    end
    private_class_method :bottle_file_list
  end
end

require "extend/os/bottles"
