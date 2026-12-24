# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Brew
      class << self
        private

        sig { params(formulae: T::Array[T::Hash[Symbol, T.untyped]]).void }
        def sort!(formulae)
          # Step 1: Sort by formula full name while putting tap formulae behind core formulae.
          #         So we can have a nicer output.
          formulae = formulae.sort do |a, b|
            if a[:full_name].exclude?("/") && b[:full_name].include?("/")
              -1
            elsif a[:full_name].include?("/") && b[:full_name].exclude?("/")
              1
            else
              a[:full_name] <=> b[:full_name]
            end
          end

          # Step 2: Sort by formula dependency topology.
          topo = Topo.new
          formulae.each do |f|
            topo[f[:name]] = topo[f[:full_name]] = f[:dependencies].filter_map do |dep|
              ff = formulae_by_name(dep)
              next if ff.blank?
              next unless ff[:any_version_installed?]

              ff[:full_name]
            end
          end

          raise "formulae_by_full_name is nil" if @formulae_by_full_name.nil?
          raise "formulae_by_name is nil" if @formulae_by_name.nil?

          # Stale keg-tab dependency data can form a cycle the live graph does not
          # have (Homebrew/homebrew-bundle#1513), so warn and continue rather than
          # aborting the whole bundle.
          sorted = topo.tsort_with_cycles do |cycles|
            cyclic = cycles.flatten
                           .filter_map { |name| @formulae_by_full_name[name] || @formulae_by_name[name] }
                           .uniq { |f| f[:full_name] }
                           .map { |f| f[:full_name] }
            warning = <<~EOS
              Formulae dependency graph sorting found a circular dependency:
                #{cyclic.join(", ")}
              This is usually caused by stale dependency data in installed keg tabs.
              If it persists, run the following commands and try again:
                brew update
                brew uninstall --ignore-dependencies --force #{cyclic.join(" ")}
            EOS
            [true, false].each do |on_request|
              names = cyclic.select do |name|
                @formulae_by_full_name.fetch(name)[:installed_on_request?] == on_request
              end
              next if names.empty?

              dependency_flag = on_request ? "" : " --as-dependency"
              warning += "  brew install#{dependency_flag} #{names.join(" ")}\n"
            end
            opoo warning
          end

          @formulae = sorted.filter_map { |name| @formulae_by_full_name[name] || @formulae_by_name[name] }
                            .uniq { |f| f[:full_name] }
        end
      end

      class Topo < Hash
        extend T::Generic
        include TSort
        include Utils::CycleTolerantTSort

        K = type_member { { fixed: String } }
        V = type_member { { fixed: T::Array[String] } }
        Elem = type_member(:out) { { fixed: [String, T::Array[String]] } }

        # TSort interface requires a broader block return type than our implementation.
        # rubocop:disable Sorbet/AllowIncompatibleOverride
        sig {
          override(allow_incompatible: true).params(block: T.proc.params(arg0: String).returns(BasicObject)).void
        }
        # rubocop:enable Sorbet/AllowIncompatibleOverride
        def each_key(&block)
          keys.each(&block)
        end
        alias tsort_each_node each_key

        sig { override.params(node: String, block: T.proc.params(arg0: String).void).void }
        def tsort_each_child(node, &block)
          fetch(node, []).sort.each(&block)
        end
      end
    end
  end
end
