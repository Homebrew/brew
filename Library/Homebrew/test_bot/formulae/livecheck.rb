# typed: strict
# frozen_string_literal: true

module Homebrew
  module TestBot
    class Formulae
      private

      sig { params(formula: Formula).void }
      def livecheck(formula)
        return unless formula.livecheck_defined?
        return if formula.livecheck.skip?

        livecheck_step = test "brew", "livecheck", "--autobump", "--formula",
                              "--json", "--full-name", formula.full_name, stdout_only: true

        return if livecheck_step.failed?

        livecheck_output = livecheck_step.output
        return if livecheck_output.blank?

        livecheck_info = JSON.parse(livecheck_output).first

        report_livecheck_error(formula, livecheck_info["messages"]) if livecheck_info["status"] == "error"

        # `status` and `version` are mutually exclusive (the presence of one
        # indicates the absence of the other)
        return if livecheck_info["status"].present?

        return if livecheck_info["version"]["newer_than_upstream"] != true

        current_version = livecheck_info["version"]["current"]
        latest_version = livecheck_info["version"]["latest"]

        newer_than_upstream_msg = if current_version.present? && latest_version.present?
          "The formula version (#{current_version}) is newer than the " \
            "version from `brew livecheck` (#{latest_version})."
        else
          "The formula version is newer than the version from `brew livecheck`."
        end

        if GitHub::Actions.env_set?
          puts GitHub::Actions::Annotation.new(
            :warning,
            newer_than_upstream_msg,
            title: "#{formula}: Formula version newer than livecheck",
            file:  formula.path.to_s.delete_prefix("#{repository}/"),
          )
        else
          opoo newer_than_upstream_msg
        end
      end

      sig {
        params(formula:  Formula,
               messages: T.nilable(T::Array[String]))
          .void
      }
      def report_livecheck_error(formula, messages)
        error_msg = if messages.present?
          messages.join("\n")
        else
          # An error message should always be provided alongside an "error"
          # status but this is a failsafe
          "Error encountered (no message provided)"
        end

        if GitHub::Actions.env_set?
          puts GitHub::Actions::Annotation.new(
            :error,
            error_msg,
            title: "#{formula}: livecheck error",
            file:  formula.path.to_s.delete_prefix("#{repository}/"),
          )
        else
          onoe error_msg
        end
      end
    end
  end
end
