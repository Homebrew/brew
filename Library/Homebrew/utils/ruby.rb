# typed: strict
# frozen_string_literal: true

module Utils
  module Ruby
    # Replace expressions at their Prism locations. A nil replacement removes the whole statement.
    sig {
      params(source: String, root: Prism::Node, edits: T::Hash[Prism::Location, T.nilable(String)],
             remove_blank_line: T::Boolean).returns(String)
    }
    def self.replace_statements(source, root, edits, remove_blank_line: false)
      result = source.dup
      if edits.any? && source.include?("<<")
        edits = edits.dup
        heredocs = T.let({}, T::Hash[Integer, T::Array[Prism::Location]])
        record_heredocs(root, edits, heredocs)

        # A call that continues after an earlier call's heredocs owns only its header and its continuation.
        edits.to_a.each do |location, replacement|
          next unless (line_heredocs = heredocs[location.start_line])

          body_end = last_heredoc_offset(location, line_heredocs)
          next unless body_end

          edits.delete(location)
          header = location.copy(length: location.slice.each_line.first.to_s.chomp.bytesize)
          # An embedded call must still join the expression that follows the heredoc.
          edits[header] = ("#{replacement}\\" if replacement)
          tail = location.copy(start_offset: body_end, length: location.end_offset - body_end)
          edits[tail] = replacement ? "" : nil if tail.length.positive?
        end
      end

      edits.sort_by { |location, _| -location.start_offset }.each do |location, replacement|
        if replacement
          result.bytesplice(location.start_offset, location.length, replacement)
        else
          remove_statement!(result, location, remove_blank_line:)
        end
      end
      result
    end

    sig { params(location: Prism::Location, line_heredocs: T::Array[Prism::Location]).returns(T.nilable(Integer)) }
    private_class_method def self.last_heredoc_offset(location, line_heredocs)
      line_heredocs.filter_map do |heredoc|
        next if heredoc.start_offset >= location.start_offset || heredoc.end_offset > location.end_offset

        heredoc.end_offset
      end.max
    end

    sig {
      params(node: Prism::Node, edits: T::Hash[Prism::Location, T.nilable(String)],
             heredocs: T::Hash[Integer, T::Array[Prism::Location]], removal: T.nilable(Prism::Location)).void
    }
    def self.record_heredocs(node, edits, heredocs, removal = nil)
      removal = node.location if edits.key?(node.location)
      case node
      when Prism::StringNode, Prism::XStringNode, Prism::InterpolatedStringNode, Prism::InterpolatedXStringNode
        if node.heredoc? && (closing = node.closing_loc)
          (heredocs[node.location.start_line] ||= []) << node.location.join(closing)
          start = case node
          when Prism::StringNode, Prism::XStringNode then node.content_loc
          else node.parts.first&.location || closing
          end
          if removal && closing.start_offset >= removal.end_offset
            # Prism can omit indentation before the first interpolation in a squiggly heredoc.
            offset = start.start_offset - start.start_column
            edits[closing.copy(start_offset: offset, length: closing.end_offset - offset)] = ""
            return
          end
        end
      end

      node.compact_child_nodes.each { |child| record_heredocs(child, edits, heredocs, removal) }
    end
    private_class_method :record_heredocs

    # Remove a Ruby statement in place, preserving other statements on its line.
    # Apply edits from the end of the source so Prism's byte offsets stay valid.
    sig { params(source: String, location: Prism::Location, remove_blank_line: T::Boolean).void }
    def self.remove_statement!(source, location, remove_blank_line: false)
      first = location.start_offset
      last = location.end_offset
      before = location.start_line_slice
      after = source.byteslice(last..).to_s
      if (line_end = after[/\A[ \t;]*(?:#.*)?(?:\r?\n|\z)/])
        if before.strip.empty?
          first -= before.bytesize
          last += line_end.bytesize
          last += source.byteslice(last..).to_s[/\A[ \t]*\r?\n/].to_s.bytesize if remove_blank_line
        else
          first -= before[/[ \t]*;[ \t]*\z/].to_s.bytesize
          last += line_end.chomp.bytesize
        end
      elsif (separator = after[/\A[ \t]*;[ \t]*/])
        last += separator.bytesize
      else
        source.bytesplice(first...last, "nil")
        return
      end
      source.bytesplice(first...last, "")
    end

    sig { params(path: T.nilable(T.any(String, Pathname))).returns(T::Boolean) }
    def self.require?(path)
      return false if path.nil?

      if defined?(Warnings)
        Warnings.ignore(/already initialized constant/, /previous definition of/) do
          Kernel.require path.to_s
        end
      else
        Kernel.require path.to_s
      end
      true
    rescue LoadError
      false
    end
  end
end
