# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Bottle
      BottleHash = T.type_alias { T::Hash[String, T.untyped] }
      private_constant :BottleHash

      private

      sig { params(formula_name: String, bottle_hash: BottleHash).void }
      def merge_bottle(formula_name, bottle_hash)
        ohai formula_name
        cellars = [*BottleSpecification::RELOCATABLE_CELLARS, BottleSpecification::ANY_SHORTER_CELLAR].map(&:to_s)

        metadata, formula_metadata = bottle_hash.fetch_values("bottle", "formula")
        bottle = BottleSpecification.new
        bottle.root_url metadata["root_url"]
        bottle.rebuild metadata["rebuild"]

        formula = Utils::Bottles.formula_from_bottle_metadata(formula_name, formula_metadata.fetch("path"))

        json = json_bottle?(formula)

        old_bottle_spec = formula.bottle_specification
        old_bottle_spec_matches = bottle_spec_matches?(formula, bottle, formula_metadata.fetch("pkg_version"))

        tag_hashes = metadata["tags"].values
        all_bottle = !args.no_all_checks? &&
                     (!old_bottle_spec_matches || bottle.rebuild != old_bottle_spec.rebuild) &&
                     Utils::Bottles.mergeable_as_all?(tag_hashes)

        if !all_bottle && old_bottle_spec.tag?(Utils::Bottles.tag(:all)) && !args.no_all_checks?
          warn_missing_all_bottle(formula.to_s, tag_hashes)
        end

        metadata["tags"].each do |tag, tag_hash|
          cellar = tag_hash["cellar"]
          cellar = cellar.to_sym if cellars.include?(cellar)

          bottle.sha256 cellar:, (all_bottle ? :all : tag.to_sym) => tag_hash["sha256"]

          break if all_bottle
        end

        unless args.write?
          print_bottle(bottle, json:)
          return
        end

        no_bottle_changes = unchanged_rebuild?(bottle, old_bottle_spec, old_bottle_spec_matches:)

        consolidate_bottle_files(formula_name, bottle_hash, bottle, all_bottle:, no_bottle_changes:)
        return if no_bottle_changes

        write_bottle(formula, formula_name, bottle_hash, bottle)
      end

      sig { params(formula: Formula).returns(T::Boolean) }
      def json_bottle?(formula)
        return false if formula.path.extname != ".jsonc"
        raise UsageError, "JSON bottles do not support --root-url-using." if args.root_url_using

        true
      end

      sig { params(bottle: BottleSpecification, json: T::Boolean).void }
      def print_bottle(bottle, json:)
        if json
          puts JSON.pretty_generate(bottle_json(bottle))
        else
          puts bottle_output(bottle, args.root_url_using)
        end
      end

      sig {
        params(formula: Formula, formula_name: String, bottle_hash: BottleHash, bottle: BottleSpecification).void
      }
      def write_bottle(formula, formula_name, bottle_hash, bottle)
        path = formula.path
        require "utils/ast"
        formula_ast = Utils::AST::FormulaAST.new(path.read) if path.extname == ".rb"
        checksums = old_checksums(formula, formula_ast, bottle_hash)
        checksums&.each { |checksum| bottle.sha256(checksum) }

        if formula_ast
          output = bottle_output(bottle, args.root_url_using)
          puts output
          if checksums
            formula_ast.replace_bottle_block(output)
          else
            formula_ast.add_bottle_block(output)
          end
          path.atomic_write(formula_ast.process)
        else
          stanza = bottle_json(bottle)
          puts JSON.pretty_generate(stanza)
          PackageJSON.update_bottle(path) { |data| data.merge!(stanza) }
        end

        return if args.no_commit?

        Utils::Git.set_name_email!
        Utils::Git.setup_gpg!

        pkg_version = bottle_hash.fetch("formula")["pkg_version"]
        short_name = Utils.name_from_full_name(formula_name)

        path.parent.cd do
          action = checksums ? "update" : "add"
          SystemCommand.safe_system "git", "commit", "--no-edit", "--verbose",
                                    "--message=#{short_name}: #{action} #{pkg_version} bottle.",
                                    "--", path
        end
      end

      sig { params(bottle: BottleSpecification).returns(Homebrew::PackageJSON::Data) }
      def bottle_json(bottle)
        files = bottle.checksums.to_h do |checksum|
          [checksum["tag"].to_s, { "cellar" => checksum["cellar"].to_s, "sha256" => checksum["digest"].to_s }]
        end
        data = { "rebuild" => bottle.rebuild, "files" => files }
        data["root_url"] = bottle.root_url unless bottle.default_root_url?
        { "bottle" => data }
      end

      sig { params(formula: Formula, bottle: BottleSpecification, pkg_version: String).returns(T::Boolean) }
      def bottle_spec_matches?(formula, bottle, pkg_version)
        old_bottle_spec = formula.bottle_specification
        return false if old_bottle_spec.collector.tags.empty? || bottle.root_url != old_bottle_spec.root_url

        if formula.tap
          old_pkg_version = FormulaVersions.new(formula).formula_at_revision("origin/HEAD", &:pkg_version)
        end
        (old_pkg_version || formula.pkg_version).to_s == pkg_version
      end

      sig {
        params(bottle: BottleSpecification, old_bottle_spec: BottleSpecification,
               old_bottle_spec_matches: T::Boolean).returns(T.nilable(T::Boolean))
      }
      def unchanged_rebuild?(bottle, old_bottle_spec, old_bottle_spec_matches:)
        return false if args.no_all_checks? || !old_bottle_spec_matches || bottle.rebuild == old_bottle_spec.rebuild

        bottle.collector.tags.all? do |tag|
          tag_spec = bottle.tag_specification_for(tag)
          old_tag_spec = old_bottle_spec.tag_specification_for(tag)
          tag_spec && old_tag_spec && tag_spec.cellar == old_tag_spec.cellar &&
            tag_spec.checksum.hexdigest == old_tag_spec.checksum.hexdigest
        end
      end

      sig {
        params(formula_name: String, bottle_hash: BottleHash, bottle: BottleSpecification,
               all_bottle: T::Boolean, no_bottle_changes: T.nilable(T::Boolean)).void
      }
      def consolidate_bottle_files(formula_name, bottle_hash, bottle, all_bottle:, no_bottle_changes:)
        metadata = bottle_hash.fetch("bottle")
        bottle_pkg_version = PkgVersion.parse(bottle_hash.fetch("formula").fetch("pkg_version"))
        metadata["tags"].each_with_index do |(tag, tag_hash), index|
          filename = ::Bottle::Filename.new(formula_name, bottle_pkg_version,
                                            Utils::Bottles::Tag.from_symbol(tag.to_sym), bottle.rebuild)

          if all_bottle && index.zero?
            all_bottle_tag_hash = tag_hash.dup

            all_filename = ::Bottle::Filename.new(formula_name, bottle_pkg_version,
                                                  Utils::Bottles::Tag.from_symbol(:all), bottle.rebuild)

            all_bottle_tag_hash["filename"] = all_filename.url_encode
            all_bottle_tag_hash["local_filename"] = all_filename.to_s
            sbom_tags = metadata["tags"].filter_map do |tag, tag_hash|
              [tag, tag_hash["sbom"]] if tag_hash["sbom"].present?
            end.to_h
            all_bottle_tag_hash["sbom"] = { "tags" => sbom_tags } if sbom_tags.present?

            metadata["cellar"] = all_bottle_tag_hash.delete("cellar")
            metadata["tags"] = { all: all_bottle_tag_hash }
            all_bottle_hash = { formula_name => bottle_hash }

            puts "Copying #{filename} to #{all_filename}" if args.verbose?
            FileUtils.rm_f all_filename.to_s
            File.open(all_filename.to_s, "wx") { |file| IO.copy_stream(filename.to_s, file) }

            write_bottle_json(all_filename.json, JSON.pretty_generate(all_bottle_hash))
          end

          if all_bottle || no_bottle_changes
            puts "Removing #{filename} and #{filename.json}" if args.verbose?
            FileUtils.rm_f [filename.to_s, filename.json]
          end
        end
      end
    end
  end
end
