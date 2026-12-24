# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Cask
      class << self
        sig { override.params(describe: T::Boolean).returns(String) }
        def dump(describe: false)
          trusted_casks = Homebrew::Trust.trusted_entries(:cask)
          casks.map do |cask|
            description = "# #{cask.desc}\n" if describe && cask.desc.present?
            config = ", args: { #{explicit_s(cask.config)} }" if cask.config.present? && cask.config.explicit.present?
            caskline = "#{description}cask \"#{cask.full_name}\"#{config}"
            caskline += ", pin: true" if cask.pinned?
            caskline += ", trusted: true" if trusted_casks.include?(cask.full_name)
            caskline
          end.join("\n")
        end

        sig { override.params(describe: T::Boolean, no_restart: T::Boolean).returns(String) }
        def dump_output(describe: false, no_restart: false)
          _ = no_restart

          dump(describe:)
        end

        sig { returns(T::Hash[String, String]) }
        def cask_oldnames
          @cask_oldnames ||= casks.each_with_object({}) do |c, hash|
            oldnames = c.old_tokens
            next if oldnames.blank?

            oldnames.each do |oldname|
              hash[oldname] = c.full_name
              if (tap_name = Utils.tap_from_full_name(c.full_name))
                hash["#{tap_name}/#{oldname}"] = c.full_name
              end
            end
          end
        end

        # Returns direct formula dependencies, preferring installed casks.
        # Recursive queries include all declared formula dependencies from current cask
        # definitions and raise if a cask is unavailable.
        sig { params(cask_list: T::Array[String], recursive: T::Boolean).returns(T::Array[String]) }
        def formula_dependencies(cask_list, recursive: false)
          return [] if cask_list.blank?

          require "cask/cask_loader"

          installed_cask_objects = recursive ? [] : casks
          cask_list.flat_map do |cask_name|
            cask = installed_cask_objects.find do |installed_cask|
              cask_name == installed_cask.to_s || cask_name == installed_cask.full_name
            end
            cask ||= begin
              ::Cask::CaskLoader.load(cask_name)
            rescue ::Cask::CaskUnavailableError
              raise if recursive

              nil
            end
            next unless cask
            next cask.depends_on.formula unless recursive

            require "bundle/brew"
            require "formula"
            require "utils/topological_hash"

            Brew.formula_names_with_dependencies(
              ::Utils::TopologicalHash.graph_package_dependencies(cask).keys.grep(Formula),
            )
          end.compact
        end

        # Return installed tokens for the requested casks and their recursive dependencies,
        # keeping unresolved references as given.
        sig { params(cask_list: T::Array[String]).returns(T::Array[String]) }
        def casks_with_dependencies(cask_list)
          return [] if cask_list.empty?

          require "cask/caskroom"

          installed = ::Cask::Caskroom.casks_by_name(casks)
          tokens = T.let(Set.new, T::Set[String])
          queue = cask_list.dup
          while (ref = queue.shift)
            cask = installed[ref.downcase]
            next unless tokens.add?(cask&.token || ref)

            queue.concat(cask.depends_on.cask) if cask
          end
          tokens.to_a
        end

        private

        sig { params(cask_config: ::Cask::Config).returns(String) }
        def explicit_s(cask_config)
          cask_config.explicit.map do |key, value|
            # inverse of #env - converts :languages config key back to --language flag
            if key == :languages
              key = "language"
              value = Array(cask_config.explicit.fetch(:languages, [])).join(",")
            end
            display_value = value.to_s.sub(/^#{Dir.home}/, "~")
            "#{key}: \"#{display_value}\""
          end.join(", ")
        end
      end
    end
  end
end
