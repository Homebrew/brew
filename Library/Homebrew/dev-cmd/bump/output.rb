# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Bump
      sig { params(formula_or_cask: T.any(Formula, Cask::Cask), title_name: String, version_info: VersionBumpInfo).void }
      def display_versions(formula_or_cask, title_name, version_info)
        current_version = version_info.current_version
        new_version = version_info.new_version
        repology_latest = version_info.repology_latest
        cooldown_skipped_version = version_info.cooldown_skipped_versions.values.max
        versions_equal = (new_version == current_version)

        title = if (repology_latest == current_version.general || !repology_latest.is_a?(Version)) && versions_equal
          if cooldown_skipped_version
            "#{title_name} #{Tty.yellow}has a new version in release cooldown#{Tty.reset}"
          else
            "#{title_name} #{Tty.green}is up to date#{Tty.reset}"
          end
        else
          title_name
        end

        current_versions = format_current_versions(version_info)
        new_versions = format_new_versions(version_info)

        throttled = formula_or_cask.livecheck.throttle || formula_or_cask.livecheck.throttle_days
        latest_versions = if cooldown_skipped_version
          cooldown_days = Utils.pluralize("day", Homebrew::RELEASE_COOLDOWN_DAYS, include_count: true)
          "#{cooldown_skipped_version} (released less than #{cooldown_days} ago)"
        else
          throttle_note = throttled ? " (throttled)" : ""
          "#{new_versions}#{throttle_note}"
        end
        ohai title
        puts <<~EOS
          Current #{version_info.version_name}  #{current_versions}
          Latest livecheck version: #{latest_versions}
        EOS
        puts "Bump-ready version:       #{new_versions}" if cooldown_skipped_version
        puts <<~EOS unless skip_repology?(formula_or_cask)
          Latest Repology version:  #{repology_latest}
        EOS
      end

      private

      sig { params(version_info: VersionBumpInfo).returns(String) }
      def format_new_versions(version_info)
        new_version = version_info.new_version
        multiple_versions = version_info.multiple_versions[:new]
        if multiple_versions && (new_version.linux_arm || new_version.linux_intel)
          architecture_versions(new_version, notes: nil)
        elsif multiple_versions && new_version.arm && new_version.intel
          "arm:   #{new_version.arm}\n                          intel: #{new_version.intel}"
        else
          new_version.general.to_s
        end
      end

      sig { params(version_info: VersionBumpInfo).returns(String) }
      def format_current_versions(version_info)
        current_version = version_info.current_version
        if version_info.multiple_versions[:current] &&
           (current_version.linux_arm || current_version.linux_intel)
          architecture_versions(current_version, notes: version_info)
        elsif version_info.multiple_versions[:current]
          arm_version = current_version.arm || current_version.general
          intel_version = current_version.intel || current_version.general
          "arm:   #{arm_version}#{version_info.version_notes(:arm)}" \
            "\n                          intel: #{intel_version}#{version_info.version_notes(:intel)}"
        else
          "#{current_version.general}#{version_info.version_notes(:general)}"
        end
      end

      sig { params(versions: BumpVersionParser, notes: T.nilable(VersionBumpInfo)).returns(String) }
      def architecture_versions(versions, notes:)
        [:arm, :intel, :linux_arm, :linux_intel].filter_map do |type|
          version = versions.public_send(type)
          next unless version

          architecture = type.to_s.tr("_", " ")
          "#{architecture}: #{version}#{notes&.version_notes(type)}"
        end.join("\n                          ")
      end
    end
  end
end
