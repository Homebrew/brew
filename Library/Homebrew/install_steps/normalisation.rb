# typed: strict
# frozen_string_literal: true

module Homebrew
  module InstallSteps
    class DSL
      sig { params(steps: ::T::Array[RawStep]).returns(Steps) }
      def self.normalise_steps(steps)
        steps.map do |step|
          step = step.to_h do |key, value|
            key = key.to_s
            [key, normalise_step_value(key, value)]
          end
          compact_step(step)
        end
      end

      sig { params(step: ::T::Hash[::String, ::T.nilable(StepValue)]).returns(Step) }
      def self.compact_step(step)
        compacted_step = ::Utils.deep_compact_blank(step.except(*PRESERVED_STEP_VALUE_KEYS)) || {}
        compacted_step = ::T.cast(compacted_step, Step)
        PRESERVED_STEP_VALUE_KEYS.each do |key|
          value = step[key]
          next if value.nil?
          next if %w[args env].include?(key) && [[], {}].include?(value)

          compacted_step[key] = value
        end
        compacted_step
      end
      private_class_method :compact_step

      sig { params(key: ::String, obj: RawStepValue).returns(::T.nilable(StepValue)) }
      def self.normalise_step_value(key, obj)
        case obj
        when ::Symbol
          obj.to_s
        when ::Array
          if %w[guards paths writable_paths].include?(key)
            obj.map { |value| normalise_path_value(value) }
          else
            obj.map(&:to_s)
          end
        when ::Hash
          if key == "env"
            values = obj.to_h { |env_key, value| [env_key.to_s, value&.to_s] }.compact
            ::T.cast(values, PathSpec)
          else
            normalise_path_value(obj)
          end
        when ::String, ::Pathname
          if %w[
            path source target command matching_certificate stdin_path stdout_path chdir
          ].include?(key)
            normalise_path_value(obj)
          else
            obj.to_s
          end
        else
          obj
        end
      end
      private_class_method :normalise_step_value

      sig { params(obj: ::T.any(::String, ::Symbol, ::Pathname, RawPathSpec)).returns(PathSpec) }
      def self.normalise_path_value(obj)
        case obj
        when ::Hash
          values = obj.to_h { |key, value| [key.to_s, value&.to_s] }.compact_blank
          ::T.cast(values, PathSpec)
        else
          { "path" => obj.to_s }
        end
      end
      private_class_method :normalise_path_value

      private

      sig {
        params(
          path:         ::T.any(::String, ::Pathname),
          base:         ::T.nilable(::T.any(::String, ::Symbol)),
          formula:      ::T.nilable(::String),
          default_base: ::T.nilable(::T.any(::String, ::Symbol)),
        ).returns(PathSpec)
      }
      def path_spec(path, base:, formula: nil, default_base: nil)
        {
          "base"    => (base || default_base_for(path, default_base))&.to_s,
          "formula" => formula,
          "path"    => path.to_s,
        }.compact_blank
      end

      sig {
        params(
          paths:        Paths,
          base:         ::T.nilable(::T.any(::String, ::Symbol)),
          default_base: ::T.nilable(::T.any(::String, ::Symbol)),
        ).returns(PathSpecs)
      }
      def path_specs(paths, base:, default_base:)
        paths = [paths] unless paths.is_a?(::Array)
        paths.map { |path| path_spec(path, base:, default_base:) }
      end

      sig {
        params(
          path:         ::T.nilable(::T.any(::String, ::Pathname)),
          default_base: ::T.nilable(::T.any(::String, ::Symbol)),
        ).returns(::T.nilable(PathSpec))
      }
      def optional_path_spec(path, default_base:)
        path_spec(path, base: nil, default_base:) if path
      end

      sig {
        params(
          path:         ::T.any(::String, ::Pathname),
          default_base: ::T.nilable(::T.any(::String, ::Symbol)),
        ).returns(::T.nilable(::T.any(::String, ::Symbol)))
      }
      def default_base_for(path, default_base)
        path = path.to_s
        return if path.start_with?("/", "~")
        return if ABSOLUTE_TEMPLATE_TOKENS.any? { |token| path.start_with?("{{#{token}}}") }

        default_base
      end
    end
  end
end
