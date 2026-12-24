# typed: strict
# frozen_string_literal: true

module Homebrew
  class UnversionedCaskChecker
    sig { returns(T::Array[Cask::Artifact::App]) }
    def apps
      @apps ||= T.let(@cask.artifacts.grep(Cask::Artifact::App), T.nilable(T::Array[Cask::Artifact::App]))
    end

    sig { returns(T::Array[Cask::Artifact::KeyboardLayout]) }
    def keyboard_layouts
      @keyboard_layouts ||= T.let(@cask.artifacts.grep(Cask::Artifact::KeyboardLayout),
                                  T.nilable(T::Array[Cask::Artifact::KeyboardLayout]))
    end

    sig { returns(T::Array[Cask::Artifact::Qlplugin]) }
    def qlplugins
      @qlplugins ||= T.let(@cask.artifacts.grep(Cask::Artifact::Qlplugin),
                           T.nilable(T::Array[Cask::Artifact::Qlplugin]))
    end

    sig { returns(T::Array[Cask::Artifact::Dictionary]) }
    def dictionaries
      @dictionaries ||= T.let(@cask.artifacts.grep(Cask::Artifact::Dictionary),
                              T.nilable(T::Array[Cask::Artifact::Dictionary]))
    end

    sig { returns(T::Array[Cask::Artifact::ScreenSaver]) }
    def screen_savers
      @screen_savers ||= T.let(@cask.artifacts.grep(Cask::Artifact::ScreenSaver),
                               T.nilable(T::Array[Cask::Artifact::ScreenSaver]))
    end

    sig { returns(T::Array[Cask::Artifact::Colorpicker]) }
    def colorpickers
      @colorpickers ||= T.let(@cask.artifacts.grep(Cask::Artifact::Colorpicker),
                              T.nilable(T::Array[Cask::Artifact::Colorpicker]))
    end

    sig { returns(T::Array[Cask::Artifact::Mdimporter]) }
    def mdimporters
      @mdimporters ||= T.let(@cask.artifacts.grep(Cask::Artifact::Mdimporter),
                             T.nilable(T::Array[Cask::Artifact::Mdimporter]))
    end

    sig { returns(T::Array[Cask::Artifact::Installer]) }
    def installers
      @installers ||= T.let(@cask.artifacts.grep(Cask::Artifact::Installer),
                            T.nilable(T::Array[Cask::Artifact::Installer]))
    end

    sig { returns(T::Array[Cask::Artifact::Pkg]) }
    def pkgs
      @pkgs ||= T.let(@cask.artifacts.grep(Cask::Artifact::Pkg), T.nilable(T::Array[Cask::Artifact::Pkg]))
    end

    sig { returns(T::Boolean) }
    def single_app_cask?
      apps.one?
    end

    sig { returns(T::Boolean) }
    def single_qlplugin_cask?
      qlplugins.one?
    end

    sig { returns(T::Boolean) }
    def single_pkg_cask?
      pkgs.one?
    end

    # Filter paths to `Info.plist` files so that ones belonging
    # to e.g. nested `.app`s are ignored.
    sig { params(paths: T::Array[Pathname]).returns(T::Array[Pathname]) }
    def top_level_info_plists(paths)
      # Go from `./Contents/Info.plist` to `./`.
      top_level_paths = paths.map { |path| path.parent.parent }

      paths.reject do |path|
        path.ascend.drop(3).intersect?(top_level_paths)
      end
    end
  end
end
