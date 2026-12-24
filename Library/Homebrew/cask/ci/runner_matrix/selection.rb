# typed: strict
# frozen_string_literal: true

module Cask
  module CI
    module RunnerMatrix
      sig { params(cask: Cask).returns(T::Hash[Runner, Float]) }
      def self.filter_runners(cask)
        filtered_runners = T.let({}, T::Hash[Runner, Float])
        if cask.supports_macos?
          # Skip macOS if no runner satisfies the cask's min/max macOS requirements.
          macos_requirements = [cask.depends_on.macos, cask.depends_on.maximum_macos]
                               .compact
                               .select(&:version_specified?)

          filtered_runners = if macos_requirements.empty?
            MACOS_RUNNERS.dup
          else
            MACOS_RUNNERS.select do |runner, _|
              macos_version = MacOSVersion.from_symbol(runner.fetch(:symbol).to_sym)
              macos_requirements.all? { |requirement| requirement.allows?(macos_version) }
            end
          end

          if filtered_runners.any?
            macos_archs = architectures(cask:, os: :macos)
            filtered_runners.select! do |runner, _|
              macos_archs.include?(runner.fetch(:arch))
            end
          end
        end

        if cask.supports_linux?
          linux_archs = architectures(cask:, os: :linux)
          filtered_runners.merge!(LINUX_RUNNERS.select do |runner, _|
            linux_archs.include?(runner.fetch(:arch))
          end)
        end

        # A cask that is disabled doesn't need to be tested
        filtered_runners.reject do |runner, _|
          tag = ::Utils::Bottles::Tag.new(system: runner.fetch(:symbol).to_sym, arch: runner.fetch(:arch).to_sym)
          cask.refresh_for_tag(tag) { cask.disabled? }
        end
      end

      sig { params(cask: Cask).returns(T::Array[Runner]) }
      def self.runners(cask:)
        filtered_runners = filter_runners(cask)

        filtered_macos_found = filtered_runners.keys.any? do |runner|
          cask.to_hash_with_variations["variations"].key?(runner.fetch(:symbol).to_sym)
        end

        # If the cask varies on a macOS version, test it on every possible macOS version.
        return filtered_runners.keys if filtered_macos_found

        macos_runners, linux_runners = filtered_runners.partition do |runner, _|
          runner.fetch(:symbol) != :linux
        end
        selected_runners = macos_runners.any? ? [random_runner(macos_runners.to_h)] : []
        selected_runners + linux_runners.map(&:first)
      end

      sig { params(cask: Cask, os: Symbol).returns(T::Array[Symbol]) }
      def self.architectures(cask:, os:)
        architectures = T.let([], T::Array[Symbol])
        [:arm, :intel].each do |arch|
          tag = ::Utils::Bottles::Tag.new(system: os, arch:)
          cask.refresh_for_tag(tag) do
            arches = cask.depends_on.arch
            if arches.blank?
              architectures = RUNNERS.keys.map { |r| r.fetch(:arch).to_sym }.uniq.sort
              next
            end

            architectures = arches.map { |arch| arch[:type] }
          end
        end

        architectures
      end

      private_class_method :architectures

      sig { params(available_runners: T::Hash[Runner, Float]).returns(Runner) }
      def self.random_runner(available_runners = MACOS_RUNNERS)
        max_runner = available_runners.max_by { |(_, weight)| rand ** (1.0 / weight) }
        raise "unexpected nil max_runner" unless max_runner

        max_runner.first
      end
    end
  end
end
