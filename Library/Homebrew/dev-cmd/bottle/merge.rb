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
        any_cellars = BottleSpecification::RELOCATABLE_CELLARS.map(&:to_s)

        metadata, formula_metadata = bottle_hash.fetch_values("bottle", "formula")
        bottle = BottleSpecification.new
        bottle.root_url metadata["root_url"]
        bottle.rebuild metadata["rebuild"]

        formula = Utils::Bottles.formula_from_bottle_metadata(formula_name, formula_metadata.fetch("path"))

        old_bottle_spec = formula.bottle_specification
        old_pkg_version = previous_pkg_version(formula)
        pkg_version = formula_metadata["pkg_version"]
        old_bottle_spec_matches = pkg_version == old_pkg_version.to_s &&
                                  bottle.root_url == old_bottle_spec.root_url &&
                                  old_bottle_spec.collector.tags.present?

        # if all the cellars and checksums are the same: we can create an
        # `all: $SHA256` bottle.
        tag_hashes = metadata["tags"].values
        all_bottle = !args.no_all_checks? &&
                     (!old_bottle_spec_matches || bottle.rebuild != old_bottle_spec.rebuild) &&
                     tag_hashes.count > 1 &&
                     tag_hashes.none? { it.dig("tab", "padded_prefix") == true } &&
                     tag_hashes.uniq { |tag_hash| "#{tag_hash["cellar"]}-#{tag_hash["sha256"]}" }.one?

        if !all_bottle && old_bottle_spec.tag?(Utils::Bottles.tag(:all)) && !args.no_all_checks?
          warn_missing_all_bottle(formula.to_s, tag_hashes)
        end

        metadata["tags"].each do |tag, tag_hash|
          cellar = tag_hash["cellar"]
          cellar = cellar.to_sym if any_cellars.include?(cellar)

          bottle.sha256 cellar:, (all_bottle ? :all : tag.to_sym) => tag_hash["sha256"]

          break if all_bottle
        end

        unless args.write?
          puts bottle_output(bottle, args.root_url_using)
          return
        end

        no_bottle_changes = if !args.no_all_checks? && old_bottle_spec_matches &&
                               bottle.rebuild != old_bottle_spec.rebuild
          identical_bottles?(bottle, old_bottle_spec)
        end

        consolidate_bottle_files(formula_name, bottle_hash, bottle, all_bottle:, no_bottle_changes:)
        return if no_bottle_changes

        write_bottle(formula, formula_name, bottle_hash, bottle)
      end

      sig { params(formula: Formula).returns(PkgVersion) }
      def previous_pkg_version(formula)
        if formula.tap
          version = FormulaVersions.new(formula).formula_at_revision("origin/HEAD", &:pkg_version)
        end
        version || formula.pkg_version
      end

      sig {
        params(formula: Formula, formula_name: String, bottle_hash: BottleHash, bottle: BottleSpecification).void
      }
      def write_bottle(formula, formula_name, bottle_hash, bottle)
        path = formula.path
        require "utils/ast"
        formula_ast = Utils::AST::FormulaAST.new(path.read)
        checksums = old_checksums(formula, formula_ast, bottle_hash)

        checksums&.each { |checksum| bottle.sha256(checksum) }
        output = bottle_output(bottle, args.root_url_using)
        puts output

        if checksums
          formula_ast.replace_bottle_block(output)
        else
          formula_ast.add_bottle_block(output)
        end
        path.atomic_write(formula_ast.process)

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

      sig { params(bottle: BottleSpecification, old_bottle_spec: BottleSpecification).returns(T::Boolean) }
      def identical_bottles?(bottle, old_bottle_spec)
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
