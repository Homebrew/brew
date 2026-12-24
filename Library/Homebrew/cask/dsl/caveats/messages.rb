# typed: strict
# frozen_string_literal: true

module Cask
  class DSL
    class Caveats
      caveat :kext do
        next unless OnSystem.os_condition_met?(:sonoma, :or_newer)

        <<~EOS
          #{cask} requires a kernel extension to work.
          If the installation fails, retry after you enable it in:
            System Settings → Privacy & Security

          For more information, refer to vendor documentation or this Apple Technical Note:
            #{Formatter.url("https://developer.apple.com/library/content/technotes/tn2459/_index.html")}
        EOS
      end

      caveat :unsigned_accessibility do |access = "Accessibility"|
        next unless OnSystem.os_condition_met?(:macos)

        # access: the category in the privacy settings the app requires.
        access = "Accessibility" if access.nil?

        <<~EOS
          #{cask} is not signed and requires #{access} access. Enable it in:
            #{::Cask::Utils.privacy_security_preference_pane(access)}

          After each update, untick and retick #{cask}.app there to restore access.
        EOS
      end

      caveat :path_environment_variable do |path|
        <<~EOS
          If your shell cannot find #{cask}, add #{path} to your PATH.
          In Bash, run:
            export PATH=#{path}:"$PATH"
        EOS
      end

      caveat :zsh_path_helper do |path|
        <<~EOS
          To add #{path} to your PATH in zsh, add this line to ~/.zprofile:
            eval `/usr/libexec/path_helper -s`
        EOS
      end

      caveat :files_in_usr_local do
        next unless HOMEBREW_PREFIX.to_s.downcase.start_with?("/usr/local")

        <<~EOS
          #{cask} installs files in /usr/local. `brew doctor` may flag these files.
        EOS
      end

      caveat :depends_on_java do |java_version = :any|
        if java_version == :any
          <<~EOS
            #{cask} requires Java. You can install the latest version with:
              brew install --cask temurin
          EOS
        elsif java_version.to_s.include?("+")
          <<~EOS
            #{cask} requires Java #{java_version}. You can install the latest version with:
              brew install --cask temurin
          EOS
        else
          <<~EOS
            #{cask} requires Java #{java_version}. You can install it with:
              brew install --cask temurin@#{java_version}
          EOS
        end
      end

      caveat :requires_rosetta do
        next unless OnSystem.os_condition_met?(:macos)
        next if Homebrew::SimulateSystem.current_arch != :arm
        next if Hardware::CPU.rosetta_installed?

        <<~EOS
          #{cask} was built for Intel Macs and requires Rosetta 2.
          Rosetta 2 is difficult to remove. To accept the licence and install it, run:
            softwareupdate --install-rosetta --agree-to-license
        EOS
      end

      caveat :logout do
        <<~EOS
          Log out and back in to finish installing #{cask}.
        EOS
      end

      caveat :reboot do
        <<~EOS
          Restart your computer to finish installing #{cask}.
        EOS
      end

      caveat :license do |web_page|
        <<~EOS
          By installing #{cask}, you agree to the licence at:
            #{Formatter.url(web_page.to_s)}
        EOS
      end

      caveat :free_license do |web_page|
        <<~EOS
          The vendor offers a free licence for #{cask} at:
            #{Formatter.url(web_page.to_s)}
        EOS
      end
    end
  end
end
