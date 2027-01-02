# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "formula"
require "api"
require "os/mac/xcode"

module Homebrew
  module DevCmd
    class Unbottled < AbstractCommand
      PORTABLE_FORMULAE = %w[
        portable-libffi
        portable-libxcrypt
        portable-libyaml
        portable-openssl
        portable-ruby
        portable-zlib
      ].freeze

      cmd_args do
        description <<~EOS
          Show the unbottled dependents of formulae.
        EOS
        flag   "--tag=",
               description: "Use the specified bottle tag (e.g. `big_sur`) instead of the current OS."
        switch "--dependents",
               description: "Skip getting analytics data and sort by number of dependents instead."
        switch "--total",
               description: "Print the number of unbottled and total formulae."
        switch "--lost",
               description: "Print the `homebrew/core` commits where bottles were lost in the last week."
        switch "--eval-all",
               description: "Evaluate all available formulae and casks, whether installed or not, to check them.",
               env:         :eval_all,
               replacement: "the default trusted-tap behaviour",
               odisabled:   true

        conflicts "--dependents", "--total", "--lost"

        named_args :formula
      end

      sig { override.void }
      def run
        Formulary.enable_factory_cache!

        bottle_tag = if (tag = args.tag)
          Utils::Bottles::Tag.from_symbol(tag.to_sym)
        else
          Utils::Bottles.tag
        end
        @bottle_tag = T.let(bottle_tag, T.nilable(Utils::Bottles::Tag))
        return unless @bottle_tag

        if args.lost?
          if args.named.present?
            raise UsageError, "`brew unbottled --lost` cannot be used with formula arguments!"
          elsif !CoreTap.instance.installed?
            raise UsageError, "`brew unbottled --lost` requires `homebrew/core` to be tapped locally!"
          else
            output_lost_bottles
            return
          end
        end

        os = @bottle_tag.system
        arch = if Hardware::CPU::INTEL_ARCHS.include?(@bottle_tag.arch)
          :intel
        elsif Hardware::CPU::ARM_ARCHS.include?(@bottle_tag.arch)
          :arm
        else
          raise "Unknown arch #{@bottle_tag.arch}."
        end

        Homebrew::SimulateSystem.with(os:, arch:) { report_unbottled }
      end

      private

      sig { void }
      def report_unbottled
        use_all_formulae = sort_by_dependents?

        ohai "Getting formulae..." if args.named.blank?

        if args.named.present?
          formulae = all_formulae = args.named.to_formulae
        elsif use_all_formulae
          formulae = all_formulae = Formula.all
          @sort = T.let(" (sorted by number of dependents)", T.nilable(String)) if args.dependents?
        else
          formulae, formula_installs = most_installed_formulae
          @sort = T.let(" (sorted by installs in the last 90 days; top 10,000 only)", T.nilable(String))

          all_formulae = Formula.all
        end

        formulae = bottle_candidates(formulae)
        all_formulae = bottle_candidates(all_formulae)

        deps_hash, dependent_counts = dependency_tree(all_formulae)

        if args.dependents?
          formulae = formulae.sort_by { |f| dependent_counts.fetch(f.name, 0) }.reverse
        elsif use_all_formulae
          output_total(formulae)
          return
        end

        noun, hash = if args.named.present?
          [nil, {}]
        elsif args.dependents?
          ["dependents", dependent_counts]
        else
          ["installs", formula_installs]
        end

        return if hash.nil?

        output_unbottled(formulae, deps_hash, noun, hash)
      end

      sig { returns(T::Boolean) }
      def sort_by_dependents?
        args.named.blank? && (args.total? || args.dependents?)
      end

      sig {
        params(formulae: T::Array[Formula]).returns([T::Hash[String, T::Array[Formula]], T::Hash[String, Integer]])
      }
      def dependency_tree(formulae)
        ohai "Populating dependency tree..."

        deps_hash = {}
        dependent_counts = Hash.new(0)

        formulae.each do |f|
          deps = Dependency.expand(f, cache_key: "unbottled") do |_, dep|
            next Dependable::PRUNE if dep.optional?
          end.map(&:to_formula)
          deps_hash[f.name] = deps

          deps.each { |dep| dependent_counts[dep.name] += 1 }
        end
        [deps_hash, dependent_counts]
      end

      sig { returns([T::Array[Formula], T::Hash[String, T.any(String, Integer)]]) }
      def most_installed_formulae
        formula_installs = {}

        ohai "Getting analytics data..."
        analytics = Homebrew::API::Analytics.fetch "install", 90

        if analytics.blank?
          raise UsageError,
                "default sort by analytics data requires " \
                "`$HOMEBREW_NO_GITHUB_API` and `$HOMEBREW_NO_ANALYTICS` to be unset."
        end

        formulae = analytics["items"].filter_map do |i|
          f = i["formula"].split.first
          next if f.include?("/")
          next if formula_installs[f].present?

          formula_installs[f] = i["count"]
          begin
            Formula[f]
          rescue FormulaUnavailableError
            nil
          end
        end
        [formulae, formula_installs]
      end

      # Portable formulae are handled separately.
      sig { params(formulae: T::Array[Formula]).returns(T::Array[Formula]) }
      def bottle_candidates(formulae)
        formulae.reject { |f| f.deprecated? || f.disabled? || PORTABLE_FORMULAE.include?(f.name) }
      end

      sig { params(formulae: T::Array[Formula]).void }
      def output_total(formulae)
        return unless @bottle_tag

        ohai "Unbottled :#{@bottle_tag} formulae"
        unbottled_formulae = formulae.count do |f|
          !f.bottle_specification.tag?(@bottle_tag, no_older_versions: true)
        end

        puts "#{unbottled_formulae}/#{formulae.length} remaining."
      end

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

      sig { void }
      def output_lost_bottles
        ohai ":#{@bottle_tag} lost bottles"

        bottle_tag_regex_fragment = " +sha256.* #{@bottle_tag}: "

        # $ git log --patch --no-ext-diff -G'^ +sha256.* sonoma:' --since=@{'1 week ago'}
        git_log = %w[git log --patch --no-ext-diff]
        git_log << "-G^#{bottle_tag_regex_fragment}"
        git_log << "--since=@{'1 week ago'}"

        bottle_tag_sha_regex = /^[+-]#{bottle_tag_regex_fragment}/

        processed_formulae = Set.new
        commit = T.let(nil, T.nilable(String))
        formula = T.let(nil, T.nilable(String))
        lost_bottles = 0

        CoreTap.instance.path.cd do
          Utils.safe_popen_read(*git_log) do |io|
            io.each_line do |line|
              case line
              when /^commit [0-9a-f]{40}$/
                # Example match: `commit 7289b409b96a752540befef1a56b8a818baf1db7`
                if commit && formula && lost_bottles.positive? && processed_formulae.exclude?(formula)
                  puts "#{commit}: bottle lost for #{formula}"
                end
                processed_formulae << formula
                commit = line.split.last
                formula = nil
              when %r{^diff --git a/Formula/}
                # Example match: `diff --git a/Formula/a/aws-cdk.rb b/Formula/a/aws-cdk.rb`
                formula = line.split("/").fetch(-1).chomp(".rb\n")
                formula = CoreTap.instance.formula_renames.fetch(formula, formula)
                lost_bottles = 0
              when bottle_tag_sha_regex
                # Example match: `-    sha256 cellar: :any_skip_relocation, sonoma: "f0a4..."`
                next if processed_formulae.include?(formula)

                case line.chr
                when "+" then lost_bottles -= 1
                when "-" then lost_bottles += 1
                end
              when /^[+] +sha256.* all: /
                # Example match: `+    sha256 cellar: :any_skip_relocation, all: "9e35..."`
                lost_bottles -= 1
              end
            end
          end
        end

        return if !commit || !formula || !lost_bottles.positive? || processed_formulae.include?(formula)

        puts "#{commit}: bottle lost for #{formula}"
      end
    end
  end
end
