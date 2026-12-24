# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Uv
      class << self
        sig { params(output: String).returns(T::Array[Tool]) }
        def parse_tool_list(output)
          entries = T.let([], T::Array[Tool])
          @requirements = {}

          output.each_line do |line|
            match = line.match(/\A(?<name>[A-Za-z0-9]\S*)\s+v\S+/)
            next unless match

            name = match[:name]
            next if name.nil?

            extras_raw = line[/\[extras:\s*([^\]]+)\]/, 1]
            name = name_with_extras(name, extras_raw)
            with_raw = line[/\[with:\s*([^\]]+)\]/, 1]
            required_raw = line[/\[required:\s*([^\]]+)\]/, 1]
            if required_raw.present? && continuation_constraint?(required_raw)
              @requirements[name] = required_raw.strip
            end

            entries << {
              name:   name,
              with:   parse_with_requirements(with_raw),
              source: parse_source(required_raw),
            }
          end

          entries.sort_by { |entry| entry[:name].to_s }
        end
        private :parse_tool_list

        sig { params(required_raw: T.nilable(String)).returns(T.nilable(String)) }
        def parse_source(required_raw)
          source = normalize_source(required_raw)
          return if source.nil?
          return if source.match?(LOCAL_SOURCE_REGEX)
          return source if source.match?(SOURCE_REQUIREMENT_REGEX)

          nil
        end
        private :parse_source

        sig { params(name: String, extras_raw: T.nilable(String)).returns(String) }
        def name_with_extras(name, extras_raw)
          return name if extras_raw.blank?

          extras = extras_raw.split(",").map(&:strip).reject(&:empty?).uniq.sort
          return name if extras.empty?

          "#{name}[#{extras.join(",")}]"
        end
        private :name_with_extras

        sig { params(with_raw: T.nilable(String)).returns(T::Array[String]) }
        def parse_with_requirements(with_raw)
          return [] if with_raw.blank?

          entries = T.let([], T::Array[String])
          with_raw.split(", ").each do |token|
            requirement = token.strip
            next if requirement.empty?

            if continuation_constraint?(requirement) && entries.any?
              last_requirement = entries.pop
              entries << "#{last_requirement}, #{normalize_constraint(requirement)}" if last_requirement
            else
              entries << requirement.sub(WITH_DIRECT_REFERENCE_REGEX, "\\1 @ ")
            end
          end

          entries.uniq.sort
        end
        private :parse_with_requirements

        sig { params(requirement: String).returns(T::Boolean) }
        def continuation_constraint?(requirement)
          requirement.match?(/\A(?:<=|>=|!=|==|~=|<|>)\s*\S/)
        end
        private :continuation_constraint?

        sig { params(requirement: String).returns(String) }
        def normalize_constraint(requirement)
          requirement.strip.sub(/\A(<=|>=|!=|==|~=|<|>)\s+/, "\\1")
        end
        private :normalize_constraint

        sig { params(with: T::Array[String]).returns(T::Array[String]) }
        def normalize_with(with)
          with.map(&:strip).reject(&:empty?).uniq.sort
        end
        private :normalize_with

        sig { params(source: T.nilable(String)).returns(T.nilable(String)) }
        def normalize_source(source)
          source.presence&.strip
        end
        private :normalize_source

        sig { params(name: String).returns(String) }
        def normalize_name(name)
          match = name.strip.match(/\A(?<base>[^\[\]]+)(?:\[(?<extras>[^\]]+)\])?\z/)
          return name.strip unless match

          base = match[:base]
          return name.strip if base.nil?

          extras_raw = match[:extras]
          return base.strip if extras_raw.blank?

          extras = extras_raw.split(",").map(&:strip).reject(&:empty?).uniq.sort
          return base.strip if extras.empty?

          "#{base.strip}[#{extras.join(",")}]"
        end
        private :normalize_name
      end
    end
  end
end
