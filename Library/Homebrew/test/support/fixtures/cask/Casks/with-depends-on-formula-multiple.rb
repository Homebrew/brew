# typed: strict

cask "with-depends-on-formula-multiple" do
  version "1.2.3"
  sha256 "67cdb8a02803ef37fdbf7e0be205863172e41a561ca446cd84f0d7ab35a99d94"

  url "file://#{TEST_FIXTURE_DIR}/cask/caffeine.zip"
  homepage "https://brew.sh/with-depends-on-formula-multiple"

  depends_on formula: "fileutils"
  depends_on formula: "unar"

  app "Caffeine.app"
end
