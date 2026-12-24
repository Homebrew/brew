# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Uv
      class << self
        sig { override.returns(T::Array[Tool]) }
        def packages
          return @packages if @packages
          return [] unless (uv = package_manager_executable)

          @packages = parse_tool_list(
            command_output(uv, args: %w[tool list --show-with --show-extras --show-version-specifiers]),
          )
        end

        sig { override.params(package: Object).returns(String) }
        def dump_name(package)
          package_name(T.cast(package, ToolEntry))
        end

        sig { override.params(package: Object).returns(T.nilable(T::Array[String])) }
        def dump_with(package)
          package_with(T.cast(package, ToolEntry))
        end

        sig { params(package: Object).returns(T.nilable(String)) }
        def dump_source(package)
          package_source(T.cast(package, ToolEntry))
        end

        sig { override.returns(T::Array[Tool]) }
        def installed_packages
          @installed_packages ||= packages.dup
        end

        sig {
          override.params(
            name:   String,
            with:   T.nilable(T::Array[String]),
            source: T.nilable(String),
          ).returns(Object)
        }
        def package_record(name, with: nil, source: nil)
          normalized_options(name, with: with || [], source:)
        end

        sig { params(name: String, with: T::Array[String], source: T.nilable(String)).returns(Tool) }
        def normalized_options(name, with:, source: nil)
          {
            name:   normalize_name(name),
            with:   normalize_with(with),
            source: normalize_source(source),
          }
        end
        private :normalized_options

        sig { params(package: ToolEntry).returns(String) }
        def package_name(package)
          package[:name]
        end
        private :package_name

        sig { params(package: ToolEntry).returns(T.nilable(T::Array[String])) }
        def package_with(package)
          if package.key?(:with)
            package[:with]
          else
            package[:options].fetch(:with, [])
          end
        end
        private :package_with

        sig { params(package: ToolEntry).returns(T.nilable(String)) }
        def package_source(package)
          return package[:source] if package.key?(:source)

          source = package[:options].fetch(:source, nil)
          T.cast(source, T.nilable(String))
        end
        private :package_source

        sig { override.params(package: Object).returns(String) }
        def dump_entry(package)
          line = super
          source = dump_source(package)
          line = "#{line}, source: #{quote(source)}" if source.present?

          line
        end
      end
    end
  end
end
