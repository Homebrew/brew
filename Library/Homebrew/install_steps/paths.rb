# typed: strict
# frozen_string_literal: true

module Homebrew
  module InstallSteps
    class Runner
      private

      sig { params(guard: PathSpec).returns(T::Boolean) }
      def guard_matches?(guard)
        return @guard_results.fetch(guard) if @guard_results.key?(guard)

        matches = case guard.fetch("condition")
        when "if_exists"
          path_spec_exists?(guard)
        when "unless_exists"
          !path_spec_exists?(guard)
        when "on"
          case guard.fetch("value")
          when "macos" then Homebrew::SimulateSystem.simulating_or_running_on_macos?
          when "linux" then Homebrew::SimulateSystem.simulating_or_running_on_linux?
          else false
          end
        else
          false
        end
        @guard_results[guard] = matches
      end

      sig { params(step: Step, key: String).returns(PathSpec) }
      def step_path(step, key)
        T.cast(step.fetch(key), PathSpec)
      end

      sig { params(step: Step, key: String).returns(PathSpecs) }
      def step_paths(step, key)
        T.cast(step.fetch(key), PathSpecs)
      end

      sig { params(step: Step).returns(T::Array[Pathname]) }
      def existing_step_paths(step)
        step_paths(step, "paths").flat_map { |spec| expand_path_glob(spec) }.select(&:exist?)
      end

      sig { params(step: Step, key: String).returns(Pathname) }
      def resolve_step_path(step, key)
        resolve_path(step_path(step, key))
      end

      sig { params(step: Step).returns(Pathname) }
      def resolve_step_source(step)
        source_spec = step_path(step, "source")
        source = resolve_path(source_spec)
        return source if step["source_glob"] != true

        sources = expand_path_glob(source_spec).select { |path| path.exist? || path.symlink? }.uniq
        raise ArgumentError, "install step source glob must match exactly one path: #{source}" if sources.length != 1

        sources.fetch(0)
      end

      sig { params(source: Pathname, target: Pathname).returns(Pathname) }
      def step_destination(source, target)
        if target.directory?
          target/source.basename
        else
          target
        end
      end

      sig { params(spec: PathSpec).returns(T::Array[Pathname]) }
      def expand_path_glob(spec)
        base = spec["base"]
        if base == "path"
          odeprecated "`base: :path` in an install steps block", "`base: :search_path`"
          base = "search_path"
        end
        if base == "search_path"
          path = expand_template_tokens(spec.fetch("path"))
          return ENV.fetch("PATH", "").split(File::PATH_SEPARATOR).flat_map do |directory|
            candidate = Pathname(directory)/path
            candidate.to_s.match?(/[?*\[{]/) ? Pathname.glob(candidate.to_s) : [candidate]
          end
        end

        path = resolve_path(spec).expand_path
        return [path] unless path.to_s.match?(/[?*\[{]/)

        Pathname.glob(path.to_s)
      end

      sig { params(spec: PathSpec).returns(T::Boolean) }
      def path_spec_exists?(spec)
        expand_path_glob(spec).any?(&:exist?)
      end

      sig { params(step: Step, key: String).returns(String) }
      def step_string(step, key)
        T.cast(step.fetch(key), String)
      end

      sig { params(spec: PathSpec).returns(String) }
      def link_source(spec)
        return expand_template_tokens(spec.fetch("path")) if spec["base"] == "relative"

        resolve_path(spec).to_s
      end
    end
  end
end
