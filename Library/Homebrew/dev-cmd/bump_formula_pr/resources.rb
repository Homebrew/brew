# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class BumpFormulaPr
      # Whether platform or conditional source declarations prevent checking patches against one release.
      sig { params(formula_ast: Utils::AST::FormulaAST).returns(T::Boolean) }
      def patch_source_ambiguous?(formula_ast)
        formula_ast.scoped_nodes.any? do |node|
          if node.is_a?(Utils::AST::SendNode)
            node.method_name == :url && node.each_ancestor(:block).grep(Utils::AST::BlockNode).any? do |parent|
              OnSystem::BLOCK_NAMES.include?(parent.method_name)
            end
          elsif !node.is_a?(Utils::AST::BlockNode) && !node.def_type? && !node.defs_type?
            node.each_descendant(:send).grep(Utils::AST::SendNode).any? do |call|
              call.method_name == :url && call.each_ancestor(:block).grep(Utils::AST::BlockNode).all? do |parent|
                [:stable, *OnSystem::BLOCK_NAMES].include?(parent.method_name)
              end
            end
          end
        end
      end

      sig {
        params(
          formula:           Formula,
          version:           String,
          resource_versions: T.nilable(T::Hash[String, T::Hash[Symbol, T.nilable(String)]]),
        ).returns(T::Hash[String, Symbol])
      }
      def update_matching_version_resources!(formula, version:, resource_versions: nil)
        resource_versions ||= {}
        formula.resources
               .select { |r| r.livecheck.formula == :parent && resource_versions[r.name].blank? }
               .to_h { |resource| [resource.name, update_resource_block!(formula, resource, version)] }
      end

      sig {
        params(
          formula:           Formula,
          resource_versions: T::Hash[String, T::Hash[Symbol, T.nilable(String)]],
        ).returns(T::Hash[String, Symbol])
      }
      def update_resources!(formula, resource_versions:)
        results = {}

        formula.resources.each do |resource|
          version_data = resource_versions[resource.name]
          next if version_data.blank?

          current_version, latest_version = version_data.values_at(:current_version, :latest_version)

          if current_version.blank? || latest_version.blank?
            opoo "Could not determine versions for resource \"#{resource.name}\""
            results[resource.name] = :version_unknown
            next
          end

          if current_version == latest_version
            results[resource.name] = :up_to_date
            next
          end

          is_downgraded = Version.new(current_version) > Version.new(latest_version)
          is_downgraded &&= current_version != resource.specs[:revision]

          begin
            result = update_resource_block!(formula, resource, latest_version)
            results[resource.name] = if result == :success && is_downgraded
              :downgraded
            else
              result
            end
          rescue => e
            opoo "Failed to update resource \"#{resource.name}\": #{e}"
            results[resource.name] = :fetch_failed
          end
        end

        results
      end

      private

      sig { returns(T.nilable(T::Hash[String, T::Hash[Symbol, T.nilable(String)]])) }
      def parse_resource_versions_arg
        return if (resource_versions = args.resource_versions).blank?

        require "json"
        resource_data = JSON.parse(resource_versions)
        resource_data.to_h do |r|
          [r["name"], { current_version: r["current_version"], latest_version: r["latest_version"] }]
        end
      rescue JSON::ParserError => e
        opoo "Failed to parse --resource-versions JSON: #{e.message}"
        nil
      end
    end
  end
end
