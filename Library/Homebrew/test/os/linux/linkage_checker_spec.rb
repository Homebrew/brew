# typed: strict
# frozen_string_literal: true

require "linkage_checker"

RSpec.describe LinkageChecker do
  describe "#unwanted_system_dylibs" do
    sig { returns(CacheStoreDatabase[String, T::Hash[String, T.anything]]) }
    def linkage_database = CacheStoreDatabase[String, T::Hash[String, T.anything]].new(:linkage)

    sig { params(name: String).returns(String) }
    def system_library(name)
      library = mktmpdir/name
      FileUtils.touch library
      library.to_s
    end

    it "leaves out the system libraries that glibc and GCC provide" do
      f = formula("testball", url: "https://brew.sh/testball-1.0.tar.gz")
      f.prefix.mkpath
      keg = Keg.new(f.prefix)
      libraries = [system_library("libc.so.6"), system_library("libfoo.so.1")]
      # Caches the keg's links, so the checker reads them instead of scanning the keg for binaries.
      database = linkage_database
      LinkageCacheStore.new(keg.to_s, database).update!(keg_files_dylibs: { "#{f.prefix}/bin/tool" => libraries })
      database.write_if_dirty!

      expect(described_class.new(keg, f, cache_db: linkage_database).unwanted_system_dylibs)
        .to eq([libraries.fetch(1)])
    end
  end
end
