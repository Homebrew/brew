# typed: strict
# frozen_string_literal: true

require "cask/cask_loader"
require "cask/caskroom"
require "formulary"
require "utils"
require "utils/output"
require "missing_formula/history"

module Homebrew
  # Helper module for checking if there is a reason a formula is missing.
  module MissingFormula
    extend Utils::Output::Mixin

    sig { params(name: String, silent: T::Boolean, show_info: T::Boolean).returns(T.nilable(String)) }
    def self.reason(name, silent: false, show_info: false)
      cask_reason(name, silent:, show_info:) || disallowed_reason(name) ||
        tap_migration_reason(name) || deleted_reason(name, silent:)
    end

    sig { params(name: String).returns(T.nilable(String)) }
    def self.disallowed_reason(name)
      case name.downcase
      when "gem", /^rubygems?$/ then <<~EOS
        macOS provides gem as part of Ruby. To install a newer version:
          brew install ruby
      EOS
      when "pip" then <<~EOS
        pip is part of the python formula:
          brew install python
      EOS
      when "pil" then <<~EOS
        Instead of PIL, consider pillow:
          brew install pillow
      EOS
      when "macruby" then <<~EOS
        MacRuby has been discontinued. Consider RubyMotion:
          brew install --cask rubymotion
      EOS
      when /(?:lib)?lzma/ then <<~EOS
        lzma is now part of the xz formula:
          brew install xz
      EOS
      when "gsutil" then <<~EOS
        gsutil is available through pip:
          pip3 install gsutil
      EOS
      when "gfortran" then <<~EOS
        GNU Fortran is part of the GCC formula:
          brew install gcc
      EOS
      when "play" then <<~EOS
        Play 2.3 replaces the play command with activator:
          brew install typesafe-activator

        You can read more about this change at:
          #{Formatter.url("https://www.playframework.com/documentation/2.3.x/Migration23")}
          #{Formatter.url("https://www.playframework.com/documentation/2.3.x/Highlights23")}
      EOS
      when "haskell-platform" then <<~EOS
        The components of the Haskell Platform are available separately.

        Glasgow Haskell Compiler:
          brew install ghc

        Cabal build system:
          brew install cabal-install

        Haskell Stack tool:
          brew install haskell-stack
      EOS
      when "mysqldump-secure" then <<~EOS
        The creator of mysqldump-secure tried to game our popularity metrics.
      EOS
      when "ngrok" then <<~EOS
        Upstream sunsetted 1.x in March 2016 and 2.x is not open-source.

        If you wish to use the 2.x release you can install it with:
          brew install --cask ngrok
      EOS
      when "cargo" then <<~EOS
        cargo is part of the rust formula:
          brew install rust
      EOS
      when "cargo-completion" then <<~EOS
        cargo-completion is part of the rust formula:
          brew install rust
      EOS
      when "uconv" then <<~EOS
        uconv is part of the icu4c formula:
          brew install icu4c
      EOS
      when "postgresql", "postgres" then <<~EOS
        postgresql breaks existing databases on upgrade without human intervention.

        See a more specific version to install with:
          brew formulae | grep postgresql@
      EOS
      end
    end

    sig { params(name: String, silent: T::Boolean, show_info: T::Boolean).returns(T.nilable(String)) }
    def self.cask_reason(name, silent: false, show_info: false)
      return if silent

      suggest_command(name, show_info ? "info" : "install")
    end

    sig { params(name: String, command: String).returns(T.nilable(String)) }
    def self.suggest_command(name, command)
      suggestion = <<~EOS
        Found a cask named "#{name}" instead. Try
          brew #{command} --cask #{name}

      EOS
      case command
      when "install"
        return unless ::Cask::CaskLoader.load(name).valid_platform?
      when "uninstall"
        cask = ::Cask::Caskroom.casks.find { |installed_cask| installed_cask.to_s == name }
        Kernel.raise ::Cask::CaskUnavailableError, name if cask.nil?
      when "info"
        Kernel.require "cask/info"

        cask = ::Cask::CaskLoader.load(name)
        suggestion = <<~EOS
          Found a cask named "#{name}" instead.

          #{::Cask::Info.get_info(cask)}
        EOS
      else
        return
      end
      suggestion
    rescue ::Cask::CaskUnavailableError
      nil
    end

    require "extend/os/missing_formula"
  end
end
