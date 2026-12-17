# typed: strict
# frozen_string_literal: true

module Homebrew
  module Livecheck
    module SkipConditions
      # Skip conditions for formulae/casks/resources referenced in a `livecheck` block
      # are treated differently than normal. We only respect certain skip
      # conditions (returning the related hash) and others are treated as
      # errors.
      sig {
        params(
          livecheck_package_or_resource:     T.any(Formula, Cask::Cask, Resource),
          original_package_or_resource_name: String,
          full_name:                         T::Boolean,
          extract_plist:                     T::Boolean,
        ).returns(T.nilable(Output::StatusHash))
      }
      def self.referenced_skip_information(
        livecheck_package_or_resource,
        original_package_or_resource_name,
        full_name: false,
        extract_plist: true
      )
        skip_info = SkipConditions.skip_information(
          livecheck_package_or_resource,
          full_name:,
          extract_plist:,
        )
        return unless skip_info

        referenced_name = Livecheck.package_or_resource_name(livecheck_package_or_resource, full_name:)
        referenced_type = case livecheck_package_or_resource
        when Formula
          :formula
        when Cask::Cask
          :cask
        when Resource
          :resource
        end

        if skip_info[:status] != "error" &&
           !(skip_info[:status] == "skipped" && livecheck_package_or_resource.livecheck.skip?)
          error_msg_end = if skip_info[:status] == "skipped"
            "automatically skipped"
          else
            "skipped as #{skip_info[:status]}"
          end

          raise "Referenced #{referenced_type} (#{referenced_name}) is #{error_msg_end}"
        end

        skip_info[referenced_type] = original_package_or_resource_name
        skip_info
      end

      # Prints default livecheck output in relation to skip conditions.
      sig { params(skip_hash: T::Hash[Symbol, T.untyped]).void }
      def self.print_skip_information(skip_hash)
        name = case skip_hash
        in { formula: String => formula } then formula
        in { cask: String => cask } then cask
        in { resource: String => resource } then "  #{resource}"
        else return
        end

        message = case skip_hash
        in { messages: [_, *] => messages, status: "skipped" } then "skipped - #{messages.join("; ")}"
        in { messages: [_, *] => messages } then messages.join("; ")
        in { status: String => status } if status.present? then status
        else return
        end

        puts "#{Tty.red}#{name}#{Tty.reset}: #{message}"
      end
    end
  end
end
