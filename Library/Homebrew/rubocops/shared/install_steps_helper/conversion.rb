# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module InstallStepsHelper
      sig { params(block_node: T.nilable(RuboCop::AST::BlockNode)).returns(T.nilable(RuboCop::AST::Node)) }
      def brew_ruby_step_node(block_node)
        return if block_node.nil?

        block_node.each_descendant(:send).each do |node|
          send_node = T.cast(node, RuboCop::AST::SendNode)
          next if send_node.receiver.present? || !send_node.method?(:run)

          command = send_node.first_argument
          next unless command&.str_type?
          next if command.str_content != "{{HOMEBREW_BREW_FILE}}"

          options = send_node.last_argument
          next unless options&.hash_type?

          args = install_options_argument(options)
          next unless args&.array_type?

          first_arg = args.child_nodes.first
          return command if first_arg&.str_type? && first_arg.str_content == "ruby"
        end

        nil
      end

      sig {
        params(
          body_node:           T.nilable(RuboCop::AST::Node),
          default_base:        Symbol,
          default_source_base: Symbol,
          default_target_base: Symbol,
          rebuild_actions:     T::Boolean,
          permission_actions:  T::Boolean,
        ).returns(T.nilable(T::Array[String]))
      }
      def simple_install_step_lines(body_node, default_base:, default_source_base:, default_target_base:,
                                    rebuild_actions: true, permission_actions: false)
        return if body_node.nil?

        direct_nodes = body_node.begin_type? ? body_node.child_nodes : [body_node]
        step_lines = direct_nodes.map do |node|
          simple_install_step_line(node, default_base:, default_source_base:, default_target_base:, rebuild_actions:,
                                   permission_actions:)
        end
        return if step_lines.any?(&:nil?)

        T.cast(step_lines, T::Array[String])
      end

      private

      sig { params(options: RuboCop::AST::Node).returns(T.nilable(RuboCop::AST::Node)) }
      def install_options_argument(options)
        T.cast(options, RuboCop::AST::HashNode).pairs.find do |pair|
          symbol_key(pair) == :args
        end&.value
      end

      sig {
        params(
          node:                RuboCop::AST::Node,
          default_base:        Symbol,
          default_source_base: Symbol,
          default_target_base: Symbol,
          rebuild_actions:     T::Boolean,
          permission_actions:  T::Boolean,
        ).returns(T.nilable(String))
      }
      def simple_install_step_line(node, default_base:, default_source_base:, default_target_base:, rebuild_actions:,
                                   permission_actions:)
        return unless node.send_type?

        send_node = T.cast(node, RuboCop::AST::SendNode)
        if rebuild_actions && send_node.receiver.nil? && send_node.method?(:system)
          return REBUILD_ACTION_STEP_LINES[send_node.source.to_s.gsub(/\s+/, " ")]
        end

        if send_node.method?(:mkpath) && send_node.arguments.empty? && send_node.receiver
          path = install_step_path(send_node.receiver)
          return mkdir_step_line(path, default_base)
        end

        if [:write, :atomic_write].include?(send_node.method_name)
          return write_call_step_line(send_node, default_base)
        end

        if permission_actions && send_node.receiver.nil?
          case send_node.method_name
          when :set_permissions
            return set_permissions_step_line(send_node, default_base)
          when :set_ownership
            return set_ownership_step_line(send_node, default_base)
          end
        end

        receiver = send_node.receiver
        return if receiver && (!receiver.const_type? || receiver.const_name != "FileUtils")

        fileutils_step_line(default_base, default_source_base, default_target_base, send_node)
      end

      sig { params(send_node: RuboCop::AST::SendNode, default_base: Symbol).returns(T.nilable(String)) }
      def write_call_step_line(send_node, default_base)
        if send_node.receiver&.const_type? && send_node.receiver&.const_name == "File"
          return if !send_node.method?(:write) || send_node.arguments.length != 2

          return write_step_line(
            install_step_path(send_node.arguments.fetch(0)),
            send_node.arguments.fetch(1),
            default_base,
          )
        end

        return if send_node.receiver.nil? || send_node.arguments.length != 1

        write_step_line(install_step_path(send_node.receiver), send_node.arguments.fetch(0), default_base)
      end

      sig {
        params(default_base: Symbol, default_source_base: Symbol, default_target_base: Symbol,
               send_node: RuboCop::AST::SendNode)
          .returns(T.nilable(String))
      }
      def fileutils_step_line(default_base, default_source_base, default_target_base, send_node)
        case send_node.method_name
        when :mkdir, :mkdir_p, :touch
          return if send_node.arguments.length != 1

          path = install_step_path(send_node.first_argument)
          return touch_step_line(path, default_base) if send_node.method?(:touch)

          mkdir_step_line(path, default_base)
        when :mv, :ln_s, :ln_sf
          return if send_node.arguments.length != 2

          source = install_step_path(send_node.arguments.fetch(0))
          target = install_step_path(send_node.arguments.fetch(1))
          return move_step_line(source, target, default_source_base, default_target_base) if send_node.method?(:mv)

          symlink_step_line(send_node.method?(:ln_sf), source, target, default_source_base, default_target_base)
        end
      end
    end
  end
end
