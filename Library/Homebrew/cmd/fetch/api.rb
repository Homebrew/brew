# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class FetchCmd
      private

      sig { returns(T::Boolean) }
      def enqueue_api_formula_bottles?
        return false unless api_fetchable?
        return false if args.only_formula_or_cask == :cask
        return false if args.deps? || args.HEAD?
        return false if args.build_from_source? || args.build_bottle?
        return false if args.bottle_tag.present?

        names = api_fetch_names(
          regex:   HOMEBREW_DEFAULT_TAP_FORMULA_REGEX,
          capture: :name,
          named:   ->(name) { Homebrew::API::Internal.formula_name?(name) },
          aliases: Homebrew::API::Internal.formula_aliases,
          renames: Homebrew::API::Internal.formula_renames,
        )
        return false if names.nil?

        bottles = T.let([], T::Array[[String, Bottle]])
        bottle_tag = Utils::Bottles.tag
        names.each do |name|
          formula_struct = Homebrew::API::Internal.formula_struct(name)
          return false if formula_struct.pour_bottle?

          bottle = Homebrew::API::FormulaBottle.bottle(name:, formula_struct:, bottle_tag:)
          return false if bottle.nil?
          return false if !args.force_bottle? && !bottle.compatible_locations?

          bottles << [name, bottle]
        end

        puts "Fetching: #{names.join(", ")}" if names.size > 1
        bottles.each do |name, bottle|
          ohai "Fetching #{name} from #{CoreTap.instance}"
          bottle.clear_cache if args.force?

          enqueue_bottle(bottle)
        end
        true
      end

      sig { returns(T::Boolean) }
      def enqueue_api_cask_downloads?
        return false unless api_fetchable?
        return false unless CoreCaskTap.instance.use_api?
        return false if args.only_formula_or_cask != :cask

        tokens = api_fetch_names(
          regex:   HOMEBREW_DEFAULT_TAP_CASK_REGEX,
          capture: :token,
          named:   ->(token) { Homebrew::API::Internal.cask_name?(token) },
          aliases: {},
          renames: Homebrew::API::Internal.cask_renames,
        )
        return false if tokens.nil?

        downloads = T.let([], T::Array[[String, Cask::Download]])
        tokens.each do |token|
          download = Homebrew::API::CaskDownload.download(
            token:,
            cask_struct: Homebrew::API::Internal.cask_struct(token),
            require_sha: Homebrew::EnvConfig.cask_opts_require_sha?,
          )
          return false if download.nil?

          downloads << [token, download]
        end

        puts "Fetching: #{tokens.join(", ")}" if tokens.size > 1
        downloads.each do |token, download|
          ohai "Fetching #{token} from #{CoreCaskTap.instance}"
          download_queue.enqueue(download)
        end
        true
      end

      sig { returns(T::Boolean) }
      def api_fetchable?
        return false if args.test?
        return false if Homebrew::EnvConfig.no_install_from_api?
        return false if args.all_platforms? || args.os.present? || args.arch.present?
        return false if ENV["HOMEBREW_TEST_GENERIC_OS"].present?

        true
      end

      sig {
        params(
          regex:   Regexp,
          capture: Symbol,
          named:   T.proc.params(name: String).returns(T::Boolean),
          aliases: T::Hash[String, String],
          renames: T::Hash[String, String],
        ).returns(T.nilable(T::Array[String]))
      }
      def api_fetch_names(regex:, capture:, named:, aliases:, renames:)
        requested_names = args.named.downcased_unique_named
        names = requested_names.filter_map do |requested_name|
          name = requested_name[regex, capture]
          next if name.blank?

          name = name.downcase
          name = aliases.fetch(name, name)
          name = renames.fetch(name, name)
          next unless named.call(name)

          name
        end
        return if names.length != requested_names.length

        names
      end
    end
  end
end
