# typed: strict
# frozen_string_literal: true

require "sorbet-runtime"
require_relative "../extend/module"

# from https://github.com/lsegal/yard/issues/484#issuecomment-442586899
module Homebrew
  module YARD
    class DocstringParser < ::YARD::DocstringParser
      # Every `Object` has these methods.
      unless const_defined?(:OVERRIDABLE_METHODS, false)
        OVERRIDABLE_METHODS = [
          :hash, :inspect, :to_s,
          :<=>, :===, :!~, :eql?, :equal?, :!, :==, :!=
        ].freeze
        private_constant :OVERRIDABLE_METHODS
      end
      unless const_defined?(:SELF_EXPLANATORY_METHODS, false)
        SELF_EXPLANATORY_METHODS = [:to_yaml, :to_json, :to_str].freeze
        private_constant :SELF_EXPLANATORY_METHODS
      end

      sig { params(content: T.nilable(String)).returns(String) }
      def parse_content(content)
        if content
          # Convert plain text to tags.
          content = content.gsub(/^\s*(?:TODO|FIXME):\s*/i, "@todo ")
          content = content.gsub(/^\s*NOTE:\s*/i, "@note ")

          # Ignore non-documentation comments.
          content = content.sub(/\A(?:typed|.*rubocop):.*/m, "")
          content = content.gsub(/^@requires_ancestor: .*\n?/, "")
        end

        content = super

        add_deprecation_tag

        api = tags.find { |tag| tag.tag_name == "api" }&.text
        is_private = tags.any? { |tag| tag.tag_name == "private" }
        visibility = directives.find { |d| d.tag.tag_name == "visibility" }&.tag&.text
        method_name = object&.name

        # Hide `#hash`, `#inspect` and `#to_s`.
        if visibility.nil? && OVERRIDABLE_METHODS.include?(method_name)
          create_directive("visibility", "private")
          visibility = "private"
        end

        # Mark everything as `@api private` by default.
        if api.nil? && !is_private
          tags << create_tag("api", "private")
          api = "private"
        end

        warn_if_undocumented(content, api, visibility, method_name)

        content
      end

      private

      sig {
        params(content: String, api: T.nilable(String), visibility: T.nilable(String),
               method_name: T.nilable(Symbol))
          .void
      }
      def warn_if_undocumented(content, api, visibility, method_name)
        # Warn about undocumented non-private APIs.
        if handler && api && api != "private" && visibility != "private" &&
           content.chomp.empty? && SELF_EXPLANATORY_METHODS.none?(method_name)
          stmt = handler.statement
          log.warn "#{api.capitalize} API should be documented:\n  " \
                   "in `#{handler.parser.file}`:#{stmt.line}:\n\n#{stmt.show}\n"
        end
      end

      sig { void }
      def add_deprecation_tag
        source = handler&.statement&.source
        return if object&.type != :method

        namespace = object.namespace.to_s

        # Only match `odeprecated`/`odisabled` for this method.
        match = source&.match(/\so(deprecated|disabled)\s+"((?:\\"|[^"])*)"(?:\s*,\s*"((?:\\"|[^"])*))?"/m)
        return unless match

        method = match[2].sub(/\#{self(?:\.class)?}/, namespace)
        return unless method.match?(/(.|#|`)#{Regexp.escape(object.name.to_s)}`/)

        type = match[1]
        replacement = match[3].sub(/\#{self(?:\.class)?}/, namespace)

        method, replacement = deprecation_links(method, replacement, namespace)

        method = nil if method&.include?('#{')
        replacement = nil if replacement&.include?('#{')
        text = deprecation_text(method, replacement, type)
        tags << create_tag("deprecated", text)
      end

      sig { params(method: T.nilable(String), replacement: T.nilable(String), type: String).returns(String) }
      def deprecation_text(method, replacement, type)
        if method
          description = "Calling #{method} is #{type}"
          description += ", use #{replacement} instead" if replacement
          "#{description}."
        elsif replacement
          "Use #{replacement} instead."
        else
          ""
        end
      end

      sig {
        params(method: String, replacement: T.nilable(String), namespace: String)
          .returns([T.nilable(String), T.nilable(String)])
      }
      def deprecation_links(method, replacement, namespace)
        if (method_name = method[/\A`([^`]*)`\Z/, 1]) && method_name.count(".#") <= 1
          method_name = method_name.delete_prefix(namespace)
          method = ("{#{method_name}}" if method_name.delete_prefix(".") != object.name(true).to_s)
        end

        if replacement &&
           (replacement_method_name = replacement[/\A`([^`]*)`\Z/, 1]) &&
           replacement_method_name.count(".#") <= 1
          replacement_method_name = replacement_method_name.delete_prefix(namespace)
          replacement = "{#{replacement_method_name}}"
        end
        [method, replacement]
      end
    end
  end
end

YARD::Docstring.default_parser = Homebrew::YARD::DocstringParser
