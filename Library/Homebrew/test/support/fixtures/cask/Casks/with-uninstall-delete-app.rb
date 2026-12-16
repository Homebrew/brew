# typed: strict

cask "with-uninstall-delete-app" do
  version "1.2.3"
  sha256 "67cdb8a02803ef37fdbf7e0be205863172e41a561ca446cd84f0d7ab35a99d94"

  url "file://#{TEST_FIXTURE_DIR}/cask/caffeine.zip"
  homepage "https://brew.sh/"

  app "Caffeine.app"

  uninstall delete: "#{appdir}/Caffeine.app"

  zap trash: "#{TEST_TMPDIR}/with_uninstall_delete_app_zap"
end
