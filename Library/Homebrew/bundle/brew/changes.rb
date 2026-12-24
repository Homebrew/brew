# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Brew
      sig { returns(T::Boolean) }
      def start_service?
        @start_service.present?
      end

      sig { returns(T::Boolean) }
      def start_service_needed?
        require "bundle/brew_services"
        start_service? && !Services.started?(@full_name)
      end

      sig { returns(T::Boolean) }
      def restart_service?
        @restart_service.present?
      end

      sig { returns(T::Boolean) }
      def restart_service_needed?
        return false unless restart_service?

        # Restart if `restart_service: :always`, or if the formula was installed or upgraded
        @restart_service.to_s == "always" || changed?
      end

      sig { returns(T::Boolean) }
      def changed?
        @changed.present?
      end

      sig { params(verbose: T::Boolean).returns(T::Boolean) }
      def service_change_state!(verbose:)
        require "bundle/brew_services"

        file = Services.versioned_service_file(@name)&.to_s

        if restart_service_needed?
          puts "Restarting #{@name} service." if verbose
          Services.restart(@full_name, file:, verbose:)
        elsif start_service_needed?
          puts "Starting #{@name} service." if verbose
          Services.start(@full_name, file:, verbose:)
        else
          true
        end
      end

      sig { params(verbose: T::Boolean).returns(T::Boolean) }
      def link_change_state!(verbose: false)
        link_args = []
        link_status = self.class.expected_link_status?(@link, keg_only: keg_only?)
        cmd = if link_status
          link_args << "--force" if !linked? && keg_only?
          link_args << "--overwrite" if @link == :overwrite
          "link" unless linked?
        elsif linked?
          "unlink"
        end

        if cmd.present?
          verb = "#{cmd}ing".capitalize
          with_args = " with #{link_args.join(" ")}" if link_args.present?
          puts "#{verb} #{@name} formula#{with_args}." if verbose
          return Bundle.brew(cmd, *link_args, @name, verbose:)
        end

        true
      end

      sig { params(verbose: T::Boolean).returns(T::Boolean) }
      def postinstall_change_state!(verbose:)
        return true if @postinstall.blank?
        return true unless changed?

        puts "Running postinstall for #{@name}: #{@postinstall}" if verbose
        Kernel.system(@postinstall) || false
      end

      sig { returns(T::Boolean) }
      def pin_needed?
        @pin && !self.class.formula_pinned?(@full_name)
      end

      sig { params(verbose: T::Boolean).returns(T::Boolean) }
      def pin_change_state!(verbose:)
        return true unless pin_needed?

        puts "Pinning #{@name} formula." if verbose
        Bundle.brew("pin", "--formula", @full_name, verbose:)
      end
    end
  end
end
