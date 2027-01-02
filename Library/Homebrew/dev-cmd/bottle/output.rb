# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Bottle
      sig {
        params(tag: Symbol, digest: T.any(Checksum, String), cellar: T.nilable(T.any(String, Symbol)),
               tag_column: Integer, digest_column: Integer).returns(String)
      }
      def generate_sha256_line(tag, digest, cellar, tag_column, digest_column)
        line = "sha256 "
        tag_column += line.length
        digest_column += line.length
        if cellar.is_a?(Symbol)
          line += "cellar: :#{cellar},"
        elsif cellar_parameter_needed?(cellar)
          line += "cellar: #{cellar.inspect},"
        end
        line += " " * (tag_column - line.length)
        line += "#{tag}:"
        line += " " * (digest_column - line.length)
        %Q(#{line}"#{digest}")
      end

      sig { params(bottle: BottleSpecification, root_url_using: T.nilable(String)).returns(String) }
      def bottle_output(bottle, root_url_using)
        cellars = bottle.checksums.filter_map do |checksum|
          cellar = checksum["cellar"]
          next unless cellar_parameter_needed? cellar

          case cellar
          when String
            cellar.inspect
          when Symbol
            ":#{cellar}"
          end
        end
        tag_column = cellars.empty? ? 0 : "cellar: #{cellars.max_by(&:length)}, ".length

        tags = bottle.checksums.map { |checksum| checksum["tag"] }
        # Start where the tag ends, add the max length of the tag, add two for the `: `
        digest_column = tag_column + tags.max_by(&:length).length + 2

        sha256_lines = bottle.checksums.map do |checksum|
          generate_sha256_line(checksum["tag"], checksum["digest"], checksum["cellar"], tag_column, digest_column)
        end
        erb_binding = bottle.instance_eval { binding }
        erb_binding.local_variable_set(:sha256_lines, sha256_lines)
        erb_binding.local_variable_set(:root_url_using, root_url_using)
        erb = ERB.new BOTTLE_ERB
        erb.result(erb_binding).gsub(/^\s*$\n/, "")
      end

      sig { params(filename: String, contents: String).void }
      def write_bottle_json(filename, contents)
        puts "Writing #{filename}" if args.verbose?
        FileUtils.rm_f filename
        File.write(filename, contents, mode: "wx")
      end

      sig { params(formula_name: String, tag_hashes: T::Array[T::Hash[String, T.anything]]).void }
      def warn_missing_all_bottle(formula_name, tag_hashes)
        github_event_path = ENV.fetch("GITHUB_EVENT_PATH", nil)
        return if github_event_path.blank?

        github_event = JSON.parse(File.read(github_event_path))
        repository = github_event.dig("repository", "full_name")
        # `brew pr-pull` runs from `workflow_dispatch`, which passes the PR as an input.
        pull_request_number = github_event.dig("pull_request", "number") ||
                              github_event.dig("inputs", "pull_request")
        return if repository.blank? || pull_request_number.blank?

        GitHub.create_issue_comment(repository, pull_request_number, <<~MARKDOWN)
          Warning: #{formula_name} should have had an `:all` bottle but one could not be created.
          #{Utils::Bottles.missing_all_bottle_publish_note.capitalize}.

          ```json
          #{JSON.pretty_generate(tag_hashes)}
          ```
        MARKDOWN
      rescue GitHub::API::Error, JSON::ParserError, Errno::ENOENT => e
        opoo "Failed to post missing `:all` bottle warning to pull request: #{e.message}"
      end

      private

      sig {
        params(formula: Formula, formula_ast: T.nilable(Utils::AST::FormulaAST),
               bottle_hash: T::Hash[String, T.untyped])
          .returns(T.nilable(T::Array[T::Hash[Symbol, T.any(String, Symbol)]]))
      }
      def old_checksums(formula, formula_ast, bottle_hash)
        old_keys = if formula_ast
          bottle_node = T.cast(formula_ast.bottle_block, T.nilable(RuboCop::AST::BlockNode))
          return if bottle_node.nil?
          return [] unless args.keep_old?

          T.cast(Utils::AST.body_children(bottle_node.body), T::Array[RuboCop::AST::SendNode]).map(&:method_name)
        else
          return if formula.bottle_specification.collector.tags.empty?
          return [] unless args.keep_old?

          [:root_url, :rebuild, :sha256]
        end

        old_bottle_spec = formula.bottle_specification
        mismatches, checksums = merge_bottle_spec(old_keys, old_bottle_spec, bottle_hash["bottle"])
        if mismatches.present?
          odie <<~EOS
            `--keep-old` was passed but there are changes in:
            #{mismatches.join("\n")}
          EOS
        end
        checksums
      end
    end
  end
end
