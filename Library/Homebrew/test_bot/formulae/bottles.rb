# typed: strict
# frozen_string_literal: true

module Homebrew
  module TestBot
    class Formulae
      sig { returns(T::Boolean) }
      def verify_local_bottles
        # Portable Ruby bottles are handled differently.
        return false if testing_portable_ruby?

        # Setting `HOMEBREW_DISABLE_LOAD_FORMULA` probably doesn't do anything here but let's set it just to be safe.
        with_env(HOMEBREW_DISABLE_LOAD_FORMULA: "1") do
          valid = T.let(true, T::Boolean)
          files_to_delete = []
          @bottle_checksums.each do |bottle_path, expected_sha256|
            unless bottle_path.exist?
              onoe "Missing bottle #{bottle_type(bottle_path)}: #{bottle_path}"
              valid = false
              next
            end
            next if (actual_sha256 = bottle_path.sha256) == expected_sha256

            onoe <<~ERROR
              Bottle checksum mismatch for #{bottle_path}!
                Expected: #{expected_sha256}
                Actual:   #{actual_sha256}
            ERROR
            files_to_delete << bottle_path
          end

          bottle_glob("**/*", Pathname.pwd, ".{json,tar.gz}", bottle_tag: "*").each do |local_bottle|
            next if @bottle_checksums.key?(local_bottle.realpath)

            onoe "Unexpected bottle #{bottle_type(local_bottle)}: #{local_bottle}"
            files_to_delete << local_bottle
          end
          return true if valid && files_to_delete.empty?

          # Delete these files so we don't end up uploading them.
          files_to_delete += files_to_delete.select(&:symlink?).map(&:realpath)
          FileUtils.rm_rf files_to_delete

          test "false" # ensure that `test-bot` exits with an error.

          false
        end
      end

      sig { params(path: Pathname).returns(String) }
      def bottle_type(path)
        if path.extname == ".json"
          "JSON"
        else
          "tarball"
        end
      end

      sig { params(formula: Formula, bottle_dir: Pathname).void }
      def annotate_missing_all_bottle(formula, bottle_dir: Pathname.pwd)
        return unless formula.bottle_specification.tag?(Utils::Bottles.tag(:all))

        bottle_tag = Utils::Bottles.tag
        if formula.path.extname == ".rb"
          require "utils/ast"

          bottle_node = Utils::AST::FormulaAST.new(formula.path.read).bottle_block
          sha256_nodes = bottle_checksums(bottle_node)
          return if sha256_nodes.any? { |sha256_node| bottle_sha256_tag?(sha256_node, :all) }

          line = sha256_nodes.find do |sha256_node|
            bottle_sha256_tag?(sha256_node, bottle_tag.to_sym)
          end&.source_range&.line
        else
          require "package_json"

          data = PackageJSON.decode(formula.path.read, jsonc: true)
          bottle = data["bottle"]
          return if bottle.is_a?(Hash) && bottle.dig("files", "all")
        end

        # This predictor only has local JSONs, so mirror the merge-time tag count
        # and cellar/checksum dedupe gates; final merge handles version/rebuild.
        local_tag_hashes = local_bottle_tags(formula, bottle_dir)
        return if local_tag_hashes.key?("all")
        return if local_tag_hashes.count < 2
        return if Utils::Bottles.mergeable_as_all?(local_tag_hashes.values)

        report_missing_all_bottle(formula, local_tag_hashes[bottle_tag.to_s], line:)
      rescue => e
        opoo "Failed to determine missing `:all` bottle impact for #{formula.full_name}: #{e}"
      end

      private

      sig {
        params(formula: Formula, tag_hash: T.nilable(T::Hash[String, Object]), line: T.nilable(Integer)).void
      }
      def report_missing_all_bottle(formula, tag_hash, line:)
        bottle_details = if tag_hash.present?
          " (cellar `#{tag_hash["cellar"]}`, sha256 `#{tag_hash["sha256"]}`)"
        else
          ""
        end
        message = "This formula had an `:all` bottle but the #{Utils::Bottles.tag} test-bot bottle is " \
                  "platform-specific#{bottle_details}. If the final bottle merge cannot create a new " \
                  "`:all` bottle, expect #{Utils::Bottles.missing_all_bottle_publish_note}; this is for " \
                  "information only and should not block merge."

        if GitHub::Actions.env_set?
          puts GitHub::Actions::Annotation.new(
            :warning,
            message,
            file:  formula.path.to_s.delete_prefix("#{repository}/"),
            line:,
            title: "#{formula}: missing :all bottle",
          )
        else
          opoo message
        end
      end

      sig { params(bottle_node: T.nilable(RuboCop::AST::Node)).returns(T::Array[RuboCop::AST::SendNode]) }
      def bottle_checksums(bottle_node)
        Utils::AST.body_children(
          bottle_node.is_a?(RuboCop::AST::BlockNode) ? bottle_node.body : nil,
        ).filter_map do |node|
          next unless node.is_a?(RuboCop::AST::SendNode)
          next if node.method_name != :sha256

          node
        end
      end

      sig { params(sha256_node: RuboCop::AST::SendNode, tag: Symbol).returns(T::Boolean) }
      def bottle_sha256_tag?(sha256_node, tag)
        sha256_node.arguments.grep(RuboCop::AST::HashNode).any? do |hash_node|
          hash_node.pairs.any? do |pair|
            Utils::AST.literal_value(pair.key) == tag ||
              Utils::AST.literal_value(pair.value) == tag
          end
        end
      end

      sig { params(formula: Formula, bottle_dir: Pathname).returns(T::Hash[String, T::Hash[String, Object]]) }
      def local_bottle_tags(formula, bottle_dir)
        local_tag_hashes = T.let({}, T::Hash[String, T::Hash[String, Object]])
        bottle_glob(formula.name, bottle_dir, ".json", bottle_tag: "*").each do |local_bottle_json|
          bottle_hash = JSON.parse(local_bottle_json.read).dig(formula.name, "bottle")
          next unless bottle_hash.is_a?(Hash)

          cellar = bottle_hash["cellar"]
          tags = bottle_hash["tags"]
          next unless tags.is_a?(Hash)

          tags.each do |tag, tag_hash|
            next if !tag.is_a?(String) || !tag_hash.is_a?(Hash)

            local_tag_hashes[tag] = tag_hash.merge("cellar" => tag_hash["cellar"] || cellar)
          end
        end
        local_tag_hashes
      end
    end
  end
end
