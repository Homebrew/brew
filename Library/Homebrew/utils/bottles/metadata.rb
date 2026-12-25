# typed: strict
# frozen_string_literal: true

module Utils
  module Bottles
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
      [tap, entry.dig("bottle", "tags", tag, "tab")]
    end
    private_class_method :bottle_json_entry

    sig { params(bottle_file: Pathname).returns(PkgVersion) }
    def self.resolve_version(bottle_file)
      version = bottle_file_list(bottle_file).first.to_s.split("/").fetch(1)
      PkgVersion.parse(version)
    end

    sig { params(bottle_file: Pathname, name: String).returns(String) }
    def self.formula_contents(bottle_file, name: resolve_formula_names(bottle_file)[0])
      bottle_version = resolve_version bottle_file
      formula_path = "#{name}/#{bottle_version}/.brew/#{name}.rb"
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
      tab.runtime_dependencies = Tab.runtime_deps_hash(formula, formula.runtime_dependencies(read_from_tab: false))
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
