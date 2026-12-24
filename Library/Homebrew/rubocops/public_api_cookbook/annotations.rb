# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module Homebrew
      class PublicApiCookbook
        private

        sig {
          params(
            cookbook_methods:   T::Hash[String, String],
            cookbook_name:      String,
            relative_path:      String,
            api_public_targets: T::Set[Integer],
          ).void
        }
        def check_cookbook_methods(cookbook_methods, cookbook_name, relative_path, api_public_targets)
          relevant_methods = cookbook_methods.select { |_, file| file == relative_path }
          return if relevant_methods.empty?

          method_names = relevant_methods.keys.to_set

          processed_source.ast&.each_descendant(:any_def, :send) do |node|
            method_name = case node.type
            when :def, :defs
              node.method_name.to_s
            when :send
              next unless [:attr_reader, :attr_accessor].include?(node.method_name)

              node.arguments.each do |arg|
                next unless arg.sym_type?

                attr_name = arg.value.to_s
                next unless method_names.include?(attr_name)
                next if api_public_targets.include?(node.loc.line)

                add_offense(node,
                            message: format(MSG, method: attr_name, cookbook: cookbook_name))
              end
              next
            end

            next if method_name.nil?
            next unless method_names.include?(method_name)
            next if api_public_targets.include?(node.loc.line)

            add_offense(node, message: format(MSG, method: method_name, cookbook: cookbook_name))
          end
        end

        # Ensure `SERVICE_COOKBOOK_METHODS` stays a 1:1 mirror of the cookbook's
        # "Service block methods" table.
        sig { void }
        def check_service_cookbook_list
          table = parse_service_block_table
          list = ApiAnnotationHelper::SERVICE_COOKBOOK_METHODS
          return if table == list

          diff = []
          if (missing_from_list = (table - list).to_a.sort).any?
            method_list = missing_from_list.map { |m| "`#{m}`" }.join(", ")
            diff << "missing from the list: #{method_list}"
          end
          if (missing_from_table = (list - table).to_a.sort).any?
            method_list = missing_from_table.map { |m| "`#{m}`" }.join(", ")
            diff << "not in the cookbook table: #{method_list}"
          end

          node = processed_source.ast&.each_descendant(:casgn)&.find do |casgn|
            casgn.const_name == "SERVICE_COOKBOOK_METHODS"
          end
          add_offense(node || processed_source.ast || processed_source.buffer.source_range,
                      message: format(MISMATCHED_SERVICE_LIST_MSG, diff: diff.join("; ")))
        end

        # Cross-check the service DSL's `@api public` annotations against the
        # "Service block methods" table: every documented method must be
        # `@api public` and every `@api public` method must be documented.
        sig { params(relative_path: String, api_public_targets: T::Set[Integer]).void }
        def check_service_methods(relative_path, api_public_targets)
          return if relative_path != "service.rb" && !relative_path.start_with?("service/")

          documented = ApiAnnotationHelper::SERVICE_COOKBOOK_METHODS
          processed_source.ast&.each_descendant(:any_def) do |node|
            method_name = node.method_name.to_s
            annotated = api_public_targets.include?(node.loc.line)

            if documented.include?(method_name) && !annotated
              add_offense(node, message: format(MSG, method: method_name, cookbook: "Formula Cookbook"))
            elsif annotated && !documented.include?(method_name)
              add_offense(node, message: format(MISSING_SERVICE_LIST_MSG, method: method_name, file: relative_path))
            end
          end
        end

        # Method names in the first (backticked) column of the "Service block
        # methods" table in docs/Formula-Cookbook.md.
        sig { returns(T::Set[String]) }
        def parse_service_block_table
          path = HOMEBREW_LIBRARY_PATH.parent.parent/"docs/Formula-Cookbook.md"
          return Set.new unless path.exist?

          lines = path.readlines
          start = lines.index { |line| line.start_with?("#### Service block methods") }
          return Set.new if start.nil?

          rest = lines[(start + 1)..] || []
          finish = rest.index { |line| line.start_with?("#") } || rest.length
          rest.first(finish).filter_map { |line| line[/\A\|\s*`([^`]+)`/, 1] }.to_set
        end
      end
    end
  end
end
