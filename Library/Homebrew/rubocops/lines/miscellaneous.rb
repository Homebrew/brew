# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module FormulaAudit
      class Miscellaneous
        private

        sig { params(body_node: RuboCop::AST::Node).void }
        def audit_deprecated_usage(body_node)
          find_every_method_call_by_name(body_node, :depends_on).each do |method|
            param = parameters(method).fetch(0)
            hash_dep(param) do |dep, option|
              find_strings(option).each do |dependency|
                next unless (match = regex_match_group(dependency, /(?:with(?:out)?-\w+|c\+\+11)/))

                problem "Dependency '#{string_content(dep)}' should not use option `#{match[0]}`"
              end
            end
          end

          find_instance_method_call(body_node, :version, :==) do |method|
            next unless parameters_passed?(method, ["HEAD"])

            problem "Use `build.head?` instead of inspecting `version`"
          end

          find_instance_method_call(body_node, "ARGV", :include?) do |method|
            next unless parameters_passed?(method, ["--HEAD"])

            problem "Use `if build.head?` instead"
          end

          find_const(body_node, "MACOS_VERSION") do
            problem "Use `MacOS.version` instead of `MACOS_VERSION`"
          end

          find_const(body_node, "MACOS_FULL_VERSION") do
            problem "Use `MacOS.full_version` instead of `MACOS_FULL_VERSION`"
          end

          conditional_dependencies(body_node) do |node, method, param, dep_node|
            dep = string_content(dep_node)
            if node.if?
              if (method == :include? && regex_match_group(param, /^with-#{dep}$/)) ||
                 (method == :with? && regex_match_group(param, /^#{dep}$/))
                offending_node(dep_node.parent)
                problem "Replace `#{node.source}` with `#{dep_node.parent.source} => :optional`"
              end
            elsif node.unless?
              if (method == :include? && regex_match_group(param, /^without-#{dep}$/)) ||
                 (method == :without? && regex_match_group(param, /^#{dep}$/))
                offending_node(dep_node.parent)
                problem "Replace `#{node.source}` with `#{dep_node.parent.source} => :recommended`"
              end
            end
          end

          find_method_with_args(body_node, :fails_with, :llvm) do
            problem "`fails_with :llvm` is now a no-op and should be removed"
          end

          find_method_with_args(body_node, :system, /^(?:otool|install_name_tool|lipo)/) do
            next unless (tool_node = offending_node)

            problem "Use ruby-macho instead of calling #{tool_node.source}"
          end

          problem "Use new-style test definitions (`test do`)" if find_method_def(body_node, :test)

          find_method_with_args(body_node, :skip_clean, :all) do
            problem "`skip_clean :all` is deprecated; brew no longer strips symbols. " \
                    "Pass explicit paths to prevent Homebrew from removing empty folders."
          end

          if find_method_def(processed_source.ast)
            raise "unexpected nil value for @offensive_node" unless @offensive_node

            problem "Define method `#{method_name(@offensive_node)}` in the class body, not at the top-level"
          end

          find_instance_method_call(body_node, "ENV", :runtime_cpu_detection) do
            next if tap_style_exception? :runtime_cpu_detection_allowlist

            problem "Formulae should be verified as having support for runtime hardware detection before " \
                    "using `ENV.runtime_cpu_detection`."
          end

          find_every_method_call_by_name(body_node, :depends_on).each do |method|
            next unless method_called?(method, :new)

            problem "`depends_on` can take requirement classes instead of instances"
          end

          find_instance_method_call(body_node, "ENV", :[]) do |method|
            next unless modifier?(method.parent)

            next unless node_equals?(parameters(method).first, "CI")

            problem 'Don\'t use `ENV["CI"]` for Homebrew CI checks.'
          end

          find_instance_method_call(body_node, "Dir", :[]) do |method|
            next if parameters(method).size != 1

            path = parameters(method).fetch(0)
            next unless path.str_type?
            next unless (match = regex_match_group(path, /^[^*{},]+$/))

            problem "`Dir([\"#{string_content(path)}\"])` is unnecessary; just use `#{match[0]}`"
          end
        end
      end
    end
  end
end
