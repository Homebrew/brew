# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Audit
      sig {
        params(cask: Cask::Cask, os_arch_combinations: T::Array[[Symbol, Symbol]], no_named_args: T::Boolean)
          .returns(T::Array[Cask::Audit::Error])
      }
      def audit_cask(cask, os_arch_combinations, no_named_args:)
        os_arch_combinations.flat_map do |os, arch|
          # Casks have no stanza values for platforms they don't support, so
          # audit them on one they do instead. `depends_on arch` can differ
          # between OSes, so read it on the OS being audited.
          os = :linux if os != :linux && !cask.supports_macos?
          os = :macos if os == :linux && !cask.supports_linux?
          cask_archs = SimulateSystem.with(os:, arch:) { reload_cask(cask) }
                                     .depends_on
                                     .arch
                                     &.map { |cask_arch| cask_arch[:type] }
          arch = OnSystem::ARCH_OPTIONS.find { cask_archs.include?(it) } if cask_archs&.exclude?(arch)

          SimulateSystem.with(os:, arch:) do
            odebug "Auditing Cask #{cask} on os #{os} and arch #{arch}"

            Cask::Auditor.audit(
              reload_cask(cask),
              # For switches, we add `|| nil` so that `nil` will be passed
              # instead of `false` if they aren't set.
              # This way, we can distinguish between "not set" and "set to false".
              audit_online:   args.online? || nil,
              audit_strict:   args.strict? || nil,

              audit_signing:  nil,
              audit_new_cask: args.new? || nil,
              audit_fix:      args.fix? || nil,
              any_named_args: !no_named_args,
              only:           args.only || [],
              except:         args.except || [],
            ).to_a
          end
        end.uniq
      end

      private

      sig { params(cask: Cask::Cask).returns(Cask::Cask) }
      def reload_cask(cask)
        path = cask.sourcefile_path
        raise Cask::CaskUnavailableError.new(cask.token, "No source file is available for audit.") if path.nil?

        if cask.loaded_from_metadata?
          Cask::CaskLoader.load_from_installed_caskfile(path)
        elsif args.fix? || cask.loaded_from_api?
          Cask::CaskLoader.from_path(path)
        else
          cask.refresh_copy
        end
      end

      sig {
        params(
          path:            T.any(String, Pathname),
          cask_audit_os:   Symbol,
          cask_audit_arch: Symbol,
        ).returns(T.nilable(Cask::Cask))
      }
      def cask_for_audit(path, cask_audit_os, cask_audit_arch)
        if cask_audit_os == :linux
          return if Utils::AST::CaskAST.new(Pathname(path).read).depends_on_macos?

          cask = SimulateSystem.with(os: :macos, arch: cask_audit_arch) do
            loaded_cask = Cask::CaskLoader.from_path(path)
            loaded_cask if loaded_cask.supports_linux?
          end
          return unless cask

          SimulateSystem.with(os: :linux, arch: cask_audit_arch) { cask.refresh }
          return cask
        end

        SimulateSystem.with(os: cask_audit_os, arch: cask_audit_arch) { Cask::CaskLoader.from_path(path) }
      end

      sig {
        params(
          results: T::Hash[
            T::Array[T.any(String, Pathname)],
            T::Array[T::Hash[Symbol, T.untyped]],
          ],
        ).void
      }
      def print_problems(results)
        results.each do |(name, path), problems|
          problem_lines = problems.map do |problem|
            status = " #{Formatter.success("[corrected]")}" if problem.fetch(:corrected)
            location = problem.fetch(:location)
            if location
              line_label = location.line&.to_s&.prepend("line ")
              column_label = location.column&.to_s&.prepend(", col ")
              location = "#{line_label}#{column_label}: "
            end
            message = problem.fetch(:message)
            indented_message = message.chomp.gsub("\n", "\n    ")
            "* #{location}#{indented_message}#{status}"
          end

          if args.display_filename?
            problem_lines.each do |l|
              puts "#{path}: #{l}"
            end
          else
            puts name, problem_lines.map { |l| l.dup.prepend("  ") }
          end
        end
      end
    end
  end
end
