# typed: strict
# frozen_string_literal: true

module FormulaCellarChecks
  sig { params(formula: Formula).returns(T.nilable(String)) }
  def check_prebuilt_npm_binaries(formula)
    return unless formula.prefix.directory?

    formula_tap = formula.tap
    return if formula_tap.blank? || !formula_tap.core_tap?

    candidates = npm_binary_candidates(formula, formula_tap)
    return if candidates.all? { |file| file.extname == ".node" }

    cache = Homebrew::PackageManagerCache.path("npm_cache")/"_cacache"
    return unless cache.directory?

    prebuilt = prebuilt_npm_files(formula, candidates, cache)
    addon_dirs = prebuilt.keys.select { |file| file.extname == ".node" }.map(&:dirname)
    prebuilt.reject! { |file, _source| file.extname == ".node" || addon_dirs.include?(file.dirname) }

    return if prebuilt.empty?

    prebuilts = prebuilt.map { |file, source| "#{file}\t(#{source})" } * "\n  "
    <<~EOS
      Prebuilt executables from npm packages were installed into #{formula}'s prefix.
      Each is byte-identical to a file in a package npm recorded downloading,
      so it was shipped rather than built from source.
      The offending files are:
        #{prebuilts}
    EOS
  end

  private

  sig { params(formula: Formula, candidates: T::Array[Pathname], cache: Pathname).returns(T::Hash[Pathname, String]) }
  def prebuilt_npm_files(formula, candidates, cache)
    archives = npm_archives(cache)
    by_size = candidates.group_by(&:size)
    minimum_size = by_size.keys.min.to_i
    digests = Hash.new { |hash, file| hash[file] = Digest::SHA256.file(file).hexdigest }
    prebuilt = {}
    archives.each do |archive, (package, hash, hex)|
      next unless large_enough_gzip?(archive, minimum_size)

      # Retaining this cache is only safe because what reads it verifies the
      # digest that named the file, so do that before trusting its contents.
      next if hash.file(archive).hexdigest != hex

      Zlib::GzipReader.open(archive.to_s) do |gzip|
        Gem::Package::TarReader.new(gzip).each do |entry|
          files = by_size[entry.header.size] if entry.file?
          next if files.nil?

          member = Digest::SHA256.hexdigest(entry.read.to_s)
          files.each do |file|
            next if digests[file] != member

            prebuilt[file.relative_path_from(formula.prefix)] = "#{entry.full_name} of #{package}"
          end
        end
      end
    rescue Zlib::Error, Gem::Package::Error
      next
    end

    prebuilt
  end

  sig { params(archive: Pathname, minimum_size: Integer).returns(T::Boolean) }
  def large_enough_gzip?(archive, minimum_size)
    # Sizes come from a `stat`, so nothing is hashed until a package carries a
    # file that could match. A gzip stream opens with a magic number, closes
    # with the uncompressed size of its contents, and is never shorter than
    # that header and footer, so anything that cannot hold a candidate is
    # skipped without decompressing it.
    gzip_magic = [0x1F, 0x8B]
    gzip_size_bytes = 4
    smallest_gzip_stream = 18
    return false if archive.size < smallest_gzip_stream
    return false if archive.binread(gzip_magic.length).to_s.bytes != gzip_magic

    uncompressed_size = archive.binread(gzip_size_bytes, archive.size - gzip_size_bytes)
    uncompressed_size.to_s.unpack1("V").to_i >= minimum_size
  end

  sig { params(formula: Formula, formula_tap: Tap).returns(T::Array[Pathname]) }
  def npm_binary_candidates(formula, formula_tap)
    # Audit exceptions apply to a versioned formula from its unversioned name.
    formula_name = formula.unversioned_formula_name || formula.name
    expected = formula_tap.audit_exception(:prebuilt_binary_allowlist, formula_name)
    return [] if expected == true

    expected = [expected] if expected.is_a?(String)
    glob_flags = File::FNM_DOTMATCH | File::FNM_EXTGLOB | File::FNM_PATHNAME
    Keg.new(formula.prefix).binary_executable_or_library_files.select do |file|
      # Prebuilt addons are a policy question of their own, but a downloaded
      # one shows that the helpers shipped beside it could not be built.
      next true if file.extname == ".node"
      next false unless binary_program?(file)

      next true unless expected.is_a?(Array)

      expected.none? { |pattern| file.fnmatch?("#{formula.prefix.realpath}/#{pattern}", glob_flags) }
    end
  end

  sig { params(cache: Pathname).returns(T::Hash[Pathname, [String, T.class_of(Digest::Base), String]]) }
  def npm_archives(cache)
    # npm keys a cached response by where it came from: make-fetch-happen uses
    # `request-cache:<url>` and pacote `tarball:<spec>`, so a key ending in an
    # HTTP(S) URL is what it downloaded, while `npm pack` output installed from
    # disk is keyed `file:` and is the formula's own build. Records are appended,
    # so the last one for a key wins and a deletion appends a null integrity.
    records = {}
    (cache/"index-v5").glob("**/*").each do |index|
      next unless index.file?

      index.each_line do |line|
        entry = JSON.parse(line.split("\t", 2).last.to_s)
        next unless entry.is_a?(Hash)

        key = entry["key"].to_s
        url = key[%r{:(https?://\S+)\z}, 1]
        next if url.nil?

        integrity = entry["integrity"]
        records[key] = integrity.is_a?(String) ? [integrity, url] : nil
      rescue JSON::ParserError, TypeError
        next
      end
    end

    # An integrity is `<algorithm>-<base64 digest>` and names the content file,
    # which is stored under the first two byte pairs of that digest in hex.
    hashes = { "sha512" => Digest::SHA512, "sha256" => Digest::SHA256, "sha1" => Digest::SHA1 }
    archives = {}
    records.values.compact.each do |integrity, url|
      algorithm, _, encoded = integrity.partition("-")
      hash = hashes[algorithm]
      next if hash.nil?

      hex = encoded.unpack1("m").to_s.unpack1("H*").to_s
      archive = cache/"content-v2"/algorithm/hex.sub(/\A(\h{2})(\h{2})/, '\1/\2/')
      next unless archive.file?

      archives[archive] ||= [url[%r{https?://[^/]+/(.+)/-/}, 1] || File.basename(url), hash, hex]
    end
    archives
  end
end
