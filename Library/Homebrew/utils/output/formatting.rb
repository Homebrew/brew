# typed: strict
# frozen_string_literal: true

module Utils
  module Output
    module Mixin
      sig {
        params(string: String, installed: T::Boolean, warning: T::Boolean, outdated: T::Boolean,
               deprecated: T::Boolean, disabled: T::Boolean, incompatible: T::Boolean, removed: T::Boolean,
               can_install: T::Boolean, mark_uninstalled: T::Boolean, bold: T.nilable(T::Boolean)).returns(String)
      }
      def pretty_install_status(string, installed:, warning: false, outdated: false, deprecated: false,
                                disabled: false, incompatible: false, removed: false, can_install: true,
                                mark_uninstalled: false, bold: nil)
        bold = installed if bold.nil?
        status = if warning
          pretty_warning(string, bold:)
        elsif installed && outdated
          pretty_upgradable(string, bold:)
        elsif installed
          pretty_installed(string)
        elsif !can_install
          pretty_cannot_install(string, bold:)
        elsif mark_uninstalled
          pretty_uninstalled(string, bold:)
        else
          pretty_unmarked(string, bold:)
        end
        if removed
          pretty_removed(status)
        elsif disabled
          pretty_disabled(status)
        elsif incompatible
          pretty_incompatible(status)
        elsif deprecated
          pretty_deprecated(status)
        else
          status
        end
      end

      sig { params(seconds: T.nilable(T.any(Integer, Float))).returns(String) }
      def pretty_duration(seconds)
        seconds = seconds.to_i
        hide_seconds = seconds > 300

        minutes, seconds = seconds.divmod(60)
        hours, minutes = minutes.divmod(60)

        res = +""

        if hours.positive?
          res << Utils.pluralize("hour", hours, include_count: true)
          return res.freeze if minutes.zero?

          res << " " << Utils.pluralize("minute", minutes, include_count: true)
          return res.freeze
        end

        if minutes.positive?
          res << Utils.pluralize("minute", minutes, include_count: true)
          return res.freeze if hide_seconds || seconds.zero?

          res << " "
        end

        res << Utils.pluralize("second", seconds, include_count: true)
        res.freeze
      end
    end
  end
end
