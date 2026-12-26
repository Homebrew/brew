# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Unbottled
      private

      sig {
        params(formulae: T::Array[Formula], deps_hash: T::Hash[String, T::Array[Formula]],
               noun: T.nilable(String), hash: T::Hash[String, T.any(String, Integer)]).void
      }
      def output_unbottled(formulae, deps_hash, noun, hash)
        return unless @bottle_tag

        ohai ":#{@bottle_tag} bottle status#{@sort}"
        any_found = T.let(false, T::Boolean)

        formulae.each do |f|
          name = f.name.downcase
          if f.disabled?
            puts "#{Tty.bold}#{Tty.green}#{name}#{Tty.reset}: formula disabled" if args.named.present?
            next
          end
          if (reason = unsupported_reason(f))
            puts "#{Tty.bold}#{Tty.red}#{name}#{Tty.reset}: #{reason}" if args.named.present?
            next
          end
          if f.bottle_specification.tag?(@bottle_tag, no_older_versions: true)
            puts "#{Tty.bold}#{Tty.green}#{name}#{Tty.reset}: already bottled" if args.named.present?
            next
          end

          deps = Array(deps_hash[f.name]).reject do |dep|
            dep.bottle_specification.tag?(@bottle_tag, no_older_versions: true)
          end

          count = " (#{hash[f.name]} #{noun})" if noun
          if deps.blank?
            puts "#{Tty.bold}#{Tty.green}#{name}#{Tty.reset}#{count}: ready to bottle"
            next
          end

          any_found ||= true
          puts "#{Tty.bold}#{Tty.yellow}#{name}#{Tty.reset}#{count}: unbottled deps: #{deps.join(" ")}"
        end
        return if any_found
        return if args.named.present?

        puts "No unbottled dependencies found."
      end

      sig { params(formula: Formula).returns(T.nilable(String)) }
      def unsupported_reason(formula)
        return unless @bottle_tag

        requirements = formula.recursive_requirements
        if @bottle_tag.linux?
          return "requires macOS" if requirements.any?(MacOSRequirement)
          if requirements.any? { |r| r.is_a?(ArchRequirement) && r.arch != @bottle_tag.arch }
            return "doesn't support #{@bottle_tag.arch} Linux"
          end
        elsif requirements.any?(LinuxRequirement)
          return "requires Linux"
        else
          macos_version = @bottle_tag.to_macos_version
          macos_satisfied = requirements.all? do |r|
            case r
            when MacOSRequirement
              next true unless r.version_specified?

              macos_version.compare(r.comparator, T.cast(r.version, MacOSVersion))
            when XcodeRequirement
              next true unless r.version

              Version.new(
                ::OS::Mac::Xcode.latest_version(macos: macos_version,
                                                arm64: @bottle_tag.standardized_arch == :arm64),
              ) >= r.version
            when ArchRequirement
              r.arch == @bottle_tag.arch
            else
              true
            end
          end
          return "doesn't support this macOS" unless macos_satisfied
        end

        nil
      end
    end
  end
end
