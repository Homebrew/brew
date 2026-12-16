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
      full_name = if (receipt_file_path = receipt_path(bottle_file))
        receipt_file = file_from_bottle(bottle_file, receipt_file_path)
        tap = Tab.from_file_content(receipt_file, "#{bottle_file}/#{receipt_file_path}").tap
        "#{tap}/#{name}" if tap.present? && !tap.core_tap?
      else
        bottle_json_path = Pathname(bottle_file.sub(/\.(?:\d+\.)?tar\.gz$/, ".json"))
        if bottle_json_path.exist? &&
           (bottle_json_path_contents = bottle_json_path.read.presence) &&
           (bottle_json = JSON.parse(bottle_json_path_contents).presence) &&
           bottle_json.is_a?(Hash)
          bottle_json.keys.first.presence
        end
      end
      full_name ||= name

      [name, full_name]
    end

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
      bottle_json_path = formula.local_bottle_path&.sub(/\.(?:\d+\.)?tar\.gz$/, ".json")

      if bottle_json_path.nil? && (tab_attributes = formula.bottle_tab_attributes.presence)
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
      elsif !tabfile.exist? && bottle_json_path&.exist?
        _, tag, = Utils::Bottles.extname_tag_rebuild(formula.local_bottle_path.to_s)
        bottle_hash = JSON.parse(File.read(bottle_json_path))
        tab_json = bottle_hash[formula.full_name]["bottle"]["tags"][tag]["tab"].to_json
        return Tab.from_file_content(tab_json, tabfile)
      else
        tab = keg.tab
      end

      tab.runtime_dependencies = begin
        f_runtime_deps = formula.runtime_dependencies(read_from_tab: false)
        Tab.runtime_deps_hash(formula, f_runtime_deps)
      end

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
