# typed: true
# frozen_string_literal: true

require "attestation/verifier"
require "utils/attestation"

RSpec.describe Homebrew::Attestation do
  # A bottle that the real `publish-commit-bottles.yml` bundle attests.
  subject(:fake_bottle) { build_bottle }

  def published_bundle = (TEST_FIXTURE_DIR/"attestation/publish-commit-bottles.json").read
  def fake_bottle_digest = "6647e78fa0031ae48458496a4c46dee645fa8f8dda44d35f3a095627590e77b1"

  def build_bottle(name: "gmp", version: "6.3.0", tag: "arm64_linux",
                   filename: "#{name}--#{version}.#{tag}.bottle.1.tar.gz", owner: nil,
                   root_url: HOMEBREW_BOTTLE_DEFAULT_DOMAIN)
    instance_double(Bottle, name:, attestation_bundle: published_bundle,
                    url:      "#{root_url}/#{name}/blobs/sha256:#{fake_bottle_digest}",
                    resource: instance_double(Resource, checksum: Checksum.new(fake_bottle_digest), owner:),
                    filename: instance_double(Bottle::Filename, name:, version:, tag:, to_s: filename))
  end

  before { Homebrew::Attestation::Verifier.verified_bundles.clear }

  describe "::required?" do
    let(:core_bottle) do
      build_bottle(owner: formula("figlet") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/figlet-1.0.tar.gz"
      end)
    end

    let(:tap) { Tap.fetch("thirdparty", "tap") }
    let(:tap_bottle) do
      build_bottle(owner: formula("figlet", tap:) do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/figlet-1.0.tar.gz"
      end)
    end

    test_each_hash({
      "requires none of a bottle of a third-party tap that does not attest" => false,
      "requires one of a bottle of a third-party tap that says it attests"  => true,
    }) do |requirement, declared|
      it requirement do
        allow(tap).to receive(:attestations_required?).and_return(declared)

        expect(described_class.required?(Utils::Bottles::Tag.from_symbol(:arm64_linux), tap_bottle)).to be(declared)
      end
    end

    it "requires an attestation only of bottles for systems Homebrew still builds bottles for" do
      oldest_supported = MacOSVersion.new(HOMEBREW_MACOS_OLDEST_SUPPORTED).to_sym
      tags = [:"arm64_#{oldest_supported}", :arm64_linux, :x86_64_linux, :all, :arm64_big_sur, oldest_supported]

      expect(tags.select { |tag| described_class.required?(Utils::Bottles::Tag.from_symbol(tag), core_bottle) })
        .to eq(tags.first(4))
    end

    it "requires an attestation of the bottles of `portable-ruby`, which are still built for an old macOS" do
      allow(core_bottle).to receive(:name).and_return("portable-ruby")

      expect(described_class.required?(Utils::Bottles::Tag.from_symbol(:big_sur), core_bottle)).to be(true)
    end
  end

  describe "::verify_bottle_bundles" do
    it "returns the bundle that attests the bottle with its verification result" do
      expect(described_class.verify_bottle_bundles(["{}", published_bundle], fake_bottle_digest,
                                                   fake_bottle.filename, signing_repo = "Homebrew/homebrew-core"))
        .to eq([published_bundle, described_class.verify_bundle(published_bundle, fake_bottle_digest, signing_repo)])
    end

    it "rejects a bundle under another repository's policy" do
      expect do
        described_class.verify_bottle_bundles([published_bundle], fake_bottle_digest, fake_bottle.filename,
                                              Homebrew::Attestation::BACKFILL_REPO)
      end.to raise_error(Homebrew::Attestation::InvalidAttestationError, /source repository does not match/)
    end
  end

  describe "::check_formula_attestation" do
    let(:fake_bottle) do
      build_bottle(owner: formula("core-attested") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/core-attested-1.0.tar.gz"
      end)
    end

    before do
      # Verification needs neither a token nor a request.
      allow(GitHub::API).to receive(:credentials).and_raise("verification read GitHub credentials")
    end

    it "verifies a homebrew/core bottle against the bundle published with it" do
      expect(described_class.check_formula_attestation(fake_bottle).dig("verificationResult", "verifiedTimestamps"))
        .to eq([{ "timestamp" => "2026-09-02T14:33:41Z" }])
    end

    it "reports when local JSON prevents verification without blaming the bottle", :aggregate_failures do
      stub_const("HOMEBREW_USING_PORTABLE_RUBY", false)
      stub_const("JSON::VERSION", "2.19.1")

      expect { Utils::Attestation.check_attestation(fake_bottle, quiet: true) }
        .to raise_error(CannotInstallFormulaError) do |error|
          expect(error.message).to include("Cannot verify the build provenance attestation for gmp",
                                           "JSON 2.19.1", "`brew vendor-install ruby`")
          expect(error.message).not_to include("maliciously inserted")
        end
    end

    test_each_hash({
      "another platform"         => "gmp--6.3.0.arm64_tahoe.bottle.1.tar.gz",
      "an older version"         => "gmp--6.2.1.arm64_linux.bottle.1.tar.gz",
      "another rebuild"          => "gmp--6.3.0.arm64_linux.bottle.tar.gz",
      "another formula's bottle" => "hello--2.12.3.arm64_linux.bottle.1.tar.gz",
    }) do |bottle, filename|
      it "rejects a published bundle whose digest is signed for #{bottle}" do
        allow(fake_bottle.filename).to receive(:to_s).and_return(filename)

        expect { described_class.check_formula_attestation fake_bottle }
          .to raise_error(Homebrew::Attestation::InvalidAttestationError, /no attestation matches subject/)
      end
    end

    it "rejects a published bundle that does not attest the formula's checksum" do
      allow(fake_bottle.resource).to receive(:checksum).and_return(Checksum.new("0" * 64))

      expect { described_class.check_formula_attestation fake_bottle }
        .to raise_error(Homebrew::Attestation::InvalidAttestationError, /None of in-toto subjects/)
    end

    it "accepts an :all bottle for any tag of the same name and version" do
      allow(fake_bottle.filename).to receive_messages(tag: "all", to_s: "gmp--6.3.0.all.bottle.1.tar.gz")

      expect { described_class.check_formula_attestation fake_bottle }.not_to raise_error
    end

    it "rejects an :all bottle for another version" do
      allow(fake_bottle.filename).to receive_messages(tag: "all", version: "6.3.1")

      expect { described_class.check_formula_attestation fake_bottle }
        .to raise_error(Homebrew::Attestation::InvalidAttestationError, /no attestation matches subject/)
    end

    it "reports a bottle published without a bundle as missing its attestation" do
      allow(fake_bottle).to receive(:attestation_bundle).and_return(nil)

      expect { described_class.check_formula_attestation fake_bottle }
        .to raise_error(Homebrew::Attestation::MissingAttestationError, /none published/)
    end

    context "with a bottle from a third-party tap" do
      let(:tap) { Tap.fetch("thirdparty", "tap") }
      let(:fake_bottle) do
        build_bottle(owner: formula("gmp", tap:) do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/gmp-6.3.0.tar.gz"
        end, root_url: "https://ghcr.io/v2/thirdparty/tap")
      end

      before do
        # The repository that signed the fixture stands in for the tap's.
        allow(tap).to receive(:remote).and_return("git@github.com:homebrew/homebrew-core.git")
        allow(fake_bottle).to receive(:github_packages_manifest_resource)
          .and_return(instance_double(Resource::BottleManifest))
      end

      it "verifies the bottle under the policy of the repository that its tap's custom remote names" do
        expect(described_class.check_formula_attestation(fake_bottle).dig("verificationResult", "verifiedTimestamps"))
          .to eq([{ "timestamp" => "2026-09-02T14:33:41Z" }])
      end

      it "rejects a bundle that another repository than the tap's signed" do
        allow(tap).to receive(:remote).and_call_original

        expect { described_class.check_formula_attestation fake_bottle }
          .to raise_error(Homebrew::Attestation::InvalidAttestationError, /source repository does not match/)
      end

      it "reports a bottle that was published without a bundle as having no attestation" do
        allow(fake_bottle).to receive(:attestation_bundle).and_return(nil)

        expect { described_class.check_formula_attestation fake_bottle }
          .to raise_error(Homebrew::Attestation::MissingAttestationError, /none published/)
      end

      it "reports a bottle that cannot have an attestation, from a tap that attests, as having none" do
        allow(tap).to receive(:attestations_required?).and_return(true)
        allow(fake_bottle).to receive_messages(github_packages_manifest_resource: nil, attestation_bundle: nil)

        expect { described_class.check_formula_attestation fake_bottle }
          .to raise_error(Homebrew::Attestation::MissingAttestationError, /none published/)
      end

      it "does not verify a bottle of a tap whose remote is not a GitHub repository" do
        allow(tap).to receive(:remote).and_return("https://gitlab.com/thirdparty/homebrew-tap")

        expect { described_class.check_formula_attestation fake_bottle }
          .to raise_error(Homebrew::Attestation::UnsupportedTapError, /cannot have attestations/)
      end

      it "verifies a Homebrew/core bottle that the tap's formula uses under Homebrew/core's policy" do
        allow(tap).to receive(:remote).and_call_original
        allow(fake_bottle).to receive(:url).and_return("#{HOMEBREW_BOTTLE_DEFAULT_DOMAIN}/gmp/blobs/sha256:abc")

        expect { described_class.check_formula_attestation fake_bottle }.not_to raise_error
      end

      it "does not verify a bottle that is not on GitHub Packages" do
        allow(fake_bottle).to receive(:github_packages_manifest_resource).and_return(nil)

        expect { described_class.check_formula_attestation fake_bottle }
          .to raise_error(Homebrew::Attestation::UnsupportedTapError, /cannot have attestations/)
      end
    end
  end

  describe "::backfill_subject" do
    it "commits a bottle from a mirror to its URL on the default domain" do
      ENV["HOMEBREW_BOTTLE_DOMAIN"] = "https://mirror.example"
      allow(fake_bottle).to receive(:url).and_return("https://mirror.example/gmp/blobs/sha256:#{fake_bottle_digest}")
      allow(fake_bottle.filename).to receive(:github_packages).and_return("gmp--6.3.0.bottle.1.tar.gz")
      default_domain_url = "#{HOMEBREW_BOTTLE_DEFAULT_DOMAIN}/gmp/blobs/sha256:#{fake_bottle_digest}"

      expect(described_class.backfill_subject(fake_bottle))
        .to eq("#{Digest::SHA256.hexdigest(default_domain_url)}--gmp--6.3.0.arm64_linux.bottle.1.tar.gz")
    end
  end

  describe "::verify_core_bottle_bundles" do
    let(:core_bundle) { (TEST_FIXTURE_DIR/"attestation/publish-commit-bottles.json").read }
    let(:fake_bottle) do
      build_bottle(name: "figlet", version: "2.2.5", tag: "arm64_ventura",
                   filename: "figlet--2.2.5.arm64_ventura.bottle.tar.gz")
    end

    def fake_bottle_digest = "0ebfa147cd1a513a86323167ab696a94b490dcd215d6685188bc376bf1313953"

    it "returns the backfilled bundle for the bottle's URL, which homebrew-core's policy rejects" do
      backfill_bundle = (TEST_FIXTURE_DIR/"attestation/backfill.json").read
      expect(described_class.verify_core_bottle_bundles([core_bundle, backfill_bundle], fake_bottle).first)
        .to eq(backfill_bundle)
    end

    it "rejects bundles that attest other bottles, with the reasons of both policies" do
      expect { described_class.verify_core_bottle_bundles([core_bundle], fake_bottle) }
        .to raise_error(Homebrew::Attestation::InvalidAttestationError, /\n/)
    end
  end

  describe "::verify_bundle" do
    def digest = "6647e78fa0031ae48458496a4c46dee645fa8f8dda44d35f3a095627590e77b1"
    sig { returns(T::Hash[String, T.untyped]) }
    subject(:bundle) { JSON.parse((TEST_FIXTURE_DIR/"attestation/publish-commit-bottles.json").read) }

    sig { returns(OpenSSL::X509::Certificate) }
    let(:leaf) do
      OpenSSL::X509::Certificate.new(
        bundle.fetch("verificationMaterial").fetch("certificate").fetch("rawBytes").unpack1("m0"),
      )
    end

    let(:entry) { verifier.parse_bundle(JSON.generate(bundle)).log_entry }

    let(:issuer) { verifier.verify_certificate(leaf, time).fetch(1) }

    let(:certificate_der) do
      # Changing the issuer also invalidates the certificate, SCT and log binding.
      allow(verifier).to receive_messages(verify_certificate: [leaf, issuer], verify_sct: nil, verify_body: nil)
      replace_issuer("1.3.6.1.4.1.57264.1.1", "https://example.com")
      leaf.tbs_bytes
      leaf.to_der
    end

    let(:issuer_mismatch) do
      raise_error(Homebrew::Attestation::InvalidAttestationError,
                  "attestation verification failed: OIDC issuer does not match")
    end

    def verifier = Homebrew::Attestation::Verifier

    def signing_repo = Homebrew::Attestation::HOMEBREW_CORE_REPO

    before do
      # Verification must never make a request.
      [[TCPSocket, :new], [TCPSocket, :open], [Socket, :tcp]].each do |socket_class, method|
        allow(socket_class).to receive(method).and_raise("verification attempted a network connection")
      end
      require "attestation/verifier"
    end

    # The bottle digests attested by the named fixture: a real bundle from that signer.
    def verified_digests(fixture, digest, signing_repo)
      described_class.verify_bundle((TEST_FIXTURE_DIR/"attestation/#{fixture}.json").read, digest, signing_repo)
                     .dig("verificationResult", "statement", "subject")
                     .map { |subject| subject.dig("digest", "sha256") }
    end

    def envelope_signature(bundle) = bundle.fetch("dsseEnvelope").fetch("signatures").fetch(0)

    def log_entry(bundle) = bundle.fetch("verificationMaterial").fetch("tlogEntries").fetch(0)

    # Swaps the case of one letter of a Base64 string: still valid Base64 for different bytes.
    def corrupt(base64) = base64.sub(/[a-z]/i, &:swapcase)

    def corrupt_signature(base64)
      bytes = base64.unpack1("m0")
      bytes.setbyte(-1, bytes.bytes.fetch(-1) ^ 1)
      [bytes].pack("m0")
    end

    it "verifies a bundle once, however many bottles it attests" do
      expect(verifier).to receive(:verify_dsse).once.and_call_original

      2.times { described_class.verify_bundle(JSON.generate(bundle), digest, signing_repo) }
    end

    it "rejects a bundle it has verified for a bottle the bundle does not attest" do
      described_class.verify_bundle(JSON.generate(bundle), digest, signing_repo)

      expect { described_class.verify_bundle(JSON.generate(bundle), "0" * 64, signing_repo) }
        .to raise_error(Homebrew::Attestation::InvalidAttestationError, /None of in-toto subjects/)
    end

    it "rejects a bundle it has verified under another repository's trust policy" do
      described_class.verify_bundle(JSON.generate(bundle), digest, signing_repo)

      expect { described_class.verify_bundle(JSON.generate(bundle), digest, Homebrew::Attestation::BACKFILL_REPO) }
        .to raise_error(Homebrew::Attestation::InvalidAttestationError)
    end

    it "verifies a publish-commit-bottles bundle" do
      expect(verified_digests("publish-commit-bottles", digest, signing_repo)).to include(digest)
    end

    it "verifies a dispatch-build-bottle bundle" do
      digest = "08cea07f0d5aa44680d79cf97dbae12da8f80e85deb70b36f0e701be0896efd5"

      expect(verified_digests("dispatch-build-bottle", digest, signing_repo)).to include(digest)
    end

    it "verifies a dispatch-rebottle bundle" do
      digest = "d3a17c017f2a07e9b1fcdbb28a13bcb77a832a13ca822c526ed3d950b579cd41"

      expect(verified_digests("dispatch-rebottle", digest, signing_repo)).to include(digest)
    end

    it "verifies a create-replacement-pr bundle" do
      digest = "518bd8bd3149f3fba00dd376aebf71d6700965aa90528ff11e676f43744df475"

      expect(verified_digests("create-replacement-pr", digest, signing_repo)).to include(digest)
    end

    it "verifies a backfill bundle" do
      digest = "0ebfa147cd1a513a86323167ab696a94b490dcd215d6685188bc376bf1313953"

      expect(verified_digests("backfill", digest, Homebrew::Attestation::BACKFILL_REPO)).to include(digest)
    end

    it "verifies a bundle signed from `master` before homebrew-core's default branch was renamed" do
      digest = "345e99255a69e9cb188a5a8e6bd8e6f50c334830c8a72877fc6b504c95e5cbd1"

      expect(verified_digests("publish-commit-bottles-master", digest, signing_repo)).to include(digest)
    end

    it "verifies a bundle whose checkpoint has the `Timestamp:` line Rekor signed until early 2024" do
      digest = "29700081d945fb21d977430b0fabefb7e38a53da955ffb2a9b1d28e14203c877"

      expect(verified_digests("publish-commit-bottles-timestamp", digest, signing_repo)).to include(digest)
    end

    it "verifies a backfill bundle signed from the `backfill` branch" do
      digest = "6ba926f8aadec9e5c30880ae6e6497d44f9045d1ca1f680baf28e67309bd8ecd"

      expect(verified_digests("backfill-branch", digest, Homebrew::Attestation::BACKFILL_REPO)).to include(digest)
    end

    it "accepts an uppercase expected SHA-256" do
      expect(verified_digests("publish-commit-bottles", digest.upcase, signing_repo)).to include(digest)
    end

    it "returns the time the transparency log recorded the signature" do
      result = described_class.verify_bundle(JSON.generate(bundle), digest, signing_repo)

      expect(result.dig("verificationResult", "verifiedTimestamps"))
        .to eq([{ "timestamp" => "2026-09-02T14:33:41Z" }])
    end

    it "rejects a bundle for another bottle" do
      expect { described_class.verify_bundle(JSON.generate(bundle), "0" * 64, signing_repo) }
        .to raise_error(Homebrew::Attestation::InvalidAttestationError, /None of in-toto subjects matches/)
    end

    context "with a repository that has no trust policy of its own, like a third-party tap's" do
      before { stub_const("Homebrew::Attestation::Verifier::POLICIES", []) }

      it "verifies a bundle that the repository signed, in whatever case it is named" do
        expect(verified_digests("publish-commit-bottles", digest, "homebrew/Homebrew-Core")).to include(digest)
      end

      it "rejects a bundle that another repository signed" do
        expect { described_class.verify_bundle(JSON.generate(bundle), digest, "thirdparty/homebrew-tap") }
          .to raise_error(Homebrew::Attestation::InvalidAttestationError, /source repository does not match/)
      end
    end

    it "holds a repository to its own trust policy in whatever case it is named" do
      stub_const("Homebrew::Attestation::Verifier::POLICIES", [
        Homebrew::Attestation::Verifier::Policy.new(
          repository: signing_repo, repository_id: "52855516", owner_id: "1503512",
          workflows: ["dispatch-rebottle.yml"], refs: { "refs/heads/main" => nil }
        ),
      ])

      expect { verified_digests("publish-commit-bottles", digest, "homebrew/HOMEBREW-CORE") }
        .to raise_error(Homebrew::Attestation::InvalidAttestationError, /SANs do not match/)
    end

    it "rejects a tampered statement" do
      envelope = bundle.fetch("dsseEnvelope")
      envelope["payload"] = [envelope.fetch("payload").unpack1("m").sub("gmp--6.3.0", "gmp--6.3.1")].pack("m0")

      expect { described_class.verify_bundle(JSON.generate(bundle), digest, signing_repo) }
        .to raise_error(Homebrew::Attestation::InvalidAttestationError)
    end

    it "rejects a tampered signature" do
      envelope_signature(bundle)["sig"] = corrupt(envelope_signature(bundle).fetch("sig"))

      expect { described_class.verify_bundle(JSON.generate(bundle), digest, signing_repo) }
        .to raise_error(Homebrew::Attestation::InvalidAttestationError)
    end

    it "rejects a tampered certificate" do
      certificate = bundle.fetch("verificationMaterial").fetch("certificate")
      certificate["rawBytes"] = corrupt(certificate.fetch("rawBytes").reverse).reverse

      expect { described_class.verify_bundle(JSON.generate(bundle), digest, signing_repo) }
        .to raise_error(Homebrew::Attestation::InvalidAttestationError)
    end

    it "rejects a tampered log time without quoting signature bytes" do
      log_entry(bundle)["integratedTime"] = (log_entry(bundle).fetch("integratedTime").to_i + 1).to_s

      expect { described_class.verify_bundle(JSON.generate(bundle), digest, signing_repo) }
        .to raise_error(Homebrew::Attestation::InvalidAttestationError,
                        "attestation verification failed: invalid inclusion promise")
    end

    it "rejects whitespace in the signed log time" do
      integrated_time = log_entry(bundle).fetch("integratedTime")
      log_entry(bundle)["integratedTime"] = " #{integrated_time}"

      expect { described_class.verify_bundle(JSON.generate(bundle), digest, signing_repo) }
        .to raise_error(Homebrew::Attestation::InvalidAttestationError)
    end

    it "rejects a log time that the log has not signed" do
      log_entry(bundle).delete("inclusionPromise")
      log_entry(bundle)["integratedTime"] = (log_entry(bundle).fetch("integratedTime").to_i + 1).to_s

      expect { described_class.verify_bundle(JSON.generate(bundle), digest, signing_repo) }
        .to raise_error(Homebrew::Attestation::InvalidAttestationError, /unsupported bundle form/)
    end

    it "rejects a field under the other name protobuf reads it by" do
      bundle["dsse_envelope"] = bundle.delete("dsseEnvelope")

      expect { described_class.verify_bundle(JSON.generate(bundle), digest, signing_repo) }
        .to raise_error(Homebrew::Attestation::InvalidAttestationError, /unsupported bundle form/)
    end

    it "rejects a tampered log inclusion proof" do
      hashes = log_entry(bundle).fetch("inclusionProof").fetch("hashes")
      hashes[0] = corrupt(hashes.fetch(0))

      expect { described_class.verify_bundle(JSON.generate(bundle), digest, signing_repo) }
        .to raise_error(Homebrew::Attestation::InvalidAttestationError)
    end

    it "rejects a log entry for another signature" do
      log_entry(bundle)["canonicalizedBody"] = ['{"apiVersion":"0.0.1","kind":"dsse","spec":{}}'].pack("m0")

      expect { described_class.verify_bundle(JSON.generate(bundle), digest, signing_repo) }
        .to raise_error(Homebrew::Attestation::InvalidAttestationError)
    end

    it "rejects malformed JSON" do
      expect { described_class.verify_bundle("{", digest, signing_repo) }
        .to raise_error(Homebrew::Attestation::InvalidAttestationError)
    end

    it "skips the JSON version check on Portable Ruby" do
      stub_const("HOMEBREW_USING_PORTABLE_RUBY", true)
      hide_const("JSON::VERSION")

      expect(verified_digests("publish-commit-bottles", digest, signing_repo)).to include(digest)
    end

    test_each(%w[2.13.0 2.14.0 2.18.0 2.18.2 2.18.3.pre 2.19.0 2.19.1 2.19.2.pre]) do |json_version|
      it "refuses JSON #{json_version} before parsing untrusted input" do
        stub_const("HOMEBREW_USING_PORTABLE_RUBY", false)
        stub_const("JSON::VERSION", json_version)
        allow(JSON).to receive(:parse).and_raise("untrusted input reached the parser")

        expect { described_class.verify_bundle('{"%%":1,"%%":2}', digest, signing_repo) }
          .to raise_error(Homebrew::Attestation::VerificationUnavailableError, /JSON #{Regexp.escape(json_version)}/)
      end
    end

    test_each(%w[2.18.3 2.19.2 2.20.0 3.0.0 3.1.0]) do |json_version|
      it "allows verification with JSON #{json_version}" do
        stub_const("HOMEBREW_USING_PORTABLE_RUBY", false)
        stub_const("JSON::VERSION", json_version)

        expect(verified_digests("publish-commit-bottles", digest, signing_repo)).to include(digest)
      end
    end

    it "reports unexpected exceptions by class without their message" do
      require "attestation/verifier"
      allow(Homebrew::Attestation::Verifier).to receive(:verify).and_raise(ArgumentError, "signature bytes")
      error = begin
        described_class.verify_bundle(JSON.generate(bundle), digest, signing_repo)
      rescue Homebrew::Attestation::InvalidAttestationError => e
        e
      end

      expect(error).to have_attributes(
        message: "attestation verification failed: ArgumentError",
        cause:   nil,
      )
    end

    it "rejects a trusted root whose validity period does not end at a time" do
      root = JSON.parse((HOMEBREW_LIBRARY_PATH/"attestation/trusted_root.json").read)
      root.fetch("certificateAuthorities").fetch(0).fetch("validFor")["end"] = 1

      expect { verifier.parse_trusted_root(JSON.generate(root)) }
        .to raise_error(Homebrew::Attestation::InvalidAttestationError, "invalid trust validity period")
    end

    def proof = entry.inclusion_proof
    def body = entry.body
    def payload = bundle.fetch("dsseEnvelope").fetch("payload").unpack1("m0")
    def signature = envelope_signature(bundle).fetch("sig").unpack1("m0")
    def time = Time.at(entry.integrated_time).utc
    def key_id = entry.log_id
    def key = verifier.trusted_key(verifier.trusted_root.transparency_logs, key_id, time)

    def replace_issuer(issuer_extension, issuer_url)
      value = if issuer_extension == "1.3.6.1.4.1.57264.1.8"
        OpenSSL::ASN1::UTF8String.new(issuer_url).to_der
      else
        issuer_url
      end
      leaf.extensions = leaf.extensions.reject do |extension|
        %w[1.3.6.1.4.1.57264.1.1 1.3.6.1.4.1.57264.1.8].include?(extension.oid)
      end + [OpenSSL::X509::Extension.new(issuer_extension, value)]
    end

    context "when JSON permits duplicate keys by default" do
      before do
        allow(JSON).to receive(:parse).and_wrap_original do |parse, source, **options|
          parse.call(source, allow_duplicate_key: true, **options)
        end
      end

      test_each(%w[mediaType integratedTime]) do |field|
        it "rejects a duplicate #{field} in the bundle" do
          duplicate = JSON.generate(bundle).sub(%Q("#{field}":), %Q("#{field}":null,"#{field}":))

          expect { described_class.verify_bundle(duplicate, digest, signing_repo) }
            .to raise_error(Homebrew::Attestation::InvalidAttestationError,
                            "attestation verification failed: JSON::ParserError")
        end
      end

      it "rejects a duplicate key with another JSON escape spelling" do
        duplicate = JSON.generate(bundle).sub('"mediaType":', '"media\\u0054ype":null,"mediaType":')

        expect { described_class.verify_bundle(duplicate, digest, signing_repo) }
          .to raise_error(Homebrew::Attestation::InvalidAttestationError,
                          "attestation verification failed: JSON::ParserError")
      end

      it "rejects duplicate keys in the trusted root" do
        duplicate = (HOMEBREW_LIBRARY_PATH/"attestation/trusted_root.json").read.insert(1, '"tlogs":null,')

        expect { verifier.parse_trusted_root(duplicate) }.to raise_error(JSON::ParserError)
      end

      it "rejects duplicate keys in the log body" do
        expect { verifier.verify_body(body.dup.insert(1, '"kind":null,'), payload, signature, leaf) }
          .to raise_error(JSON::ParserError)
      end

      it "rejects duplicate keys in the statement" do
        expect { verifier.verify_statement(payload.dup.insert(1, '"_type":null,'), digest) }
          .to raise_error(JSON::ParserError)
      end

      it "treats percent signs in duplicate keys as literal text" do
        expect { verifier.parse_bundle('{"%%":1,"%%":2}') }
          .to raise_error(JSON::ParserError, /duplicate key "%%"/)
      end
    end

    def policy = Homebrew::Attestation::Verifier::POLICIES.fetch(0)

    def expect_invalid_bundle
      expect { described_class.verify_bundle(JSON.generate(bundle), digest, signing_repo) }
        .to raise_error(Homebrew::Attestation::InvalidAttestationError)
    end

    def expect_invalid_certificate
      leaf.tbs_bytes
      bundle.fetch("verificationMaterial").fetch("certificate")["rawBytes"] = [leaf.to_der].pack("m0")
      expect_invalid_bundle
    end

    def isolate_sct
      # Changing the SCT also invalidates the certificate and its log binding.
      allow(verifier).to receive(:verify_certificate).and_return([leaf, issuer])
      allow(verifier).to receive(:verify_body)
    end

    def root_with_invalid_boundary(kind, boundary)
      root = JSON.parse((HOMEBREW_LIBRARY_PATH/"attestation/trusted_root.json").read, symbolize_names: true)
      offset = { start: 1, end: -1 }.fetch(boundary)
      root.fetch(kind).each do |authority|
        authority.fetch(:publicKey, authority).fetch(:validFor)[boundary] = (time + offset).iso8601
      end
      verifier.parse_trusted_root(JSON.generate(root))
    end

    context "with individual verification checks" do
      it "rejects a bundle with an invalid promise" do
        promise = log_entry(bundle).fetch("inclusionPromise")
        promise["signedEntryTimestamp"] = corrupt_signature(promise.fetch("signedEntryTimestamp"))
        expect_invalid_bundle
      end

      it "rejects a bundle with another checkpoint" do
        other = JSON.parse((TEST_FIXTURE_DIR/"attestation/dispatch-rebottle.json").read)
        log_entry(bundle).fetch("inclusionProof")["checkpoint"] =
          log_entry(other).fetch("inclusionProof").fetch("checkpoint")
        expect_invalid_bundle
      end

      it "rejects a bundle signed by another CA" do
        leaf.sign(OpenSSL::PKey::EC.generate("prime256v1"), "SHA256")
        expect_invalid_certificate
      end

      it "rejects a bundle with a missing SCT" do
        isolate_sct
        leaf.extensions = leaf.extensions.reject { |ext| ext.oid == "ct_precert_scts" }
        expect_invalid_certificate
      end

      it "rejects a bundle with an altered DSSE signature" do
        envelope_signature(bundle)["sig"] = corrupt_signature(envelope_signature(bundle).fetch("sig"))
        allow(verifier).to receive(:verify_body) # The log also binds the signature.
        expect_invalid_bundle
      end

      it "rejects a bundle with an obsolete statement type" do
        statement = JSON.parse(payload).merge("_type" => "https://in-toto.io/Statement/v0.1")
        bundle.fetch("dsseEnvelope")["payload"] = [JSON.generate(statement)].pack("m0")
        expect_invalid_bundle
      end

      it "rejects a bundle with another OIDC issuer", :aggregate_failures do
        expect(OpenSSL::X509::Certificate.new(certificate_der).extensions)
          .to include(have_attributes(oid: "1.3.6.1.4.1.57264.1.1", value_der: "https://example.com"))
        bundle.fetch("verificationMaterial").fetch("certificate")["rawBytes"] = [certificate_der].pack("m0")
        expect { described_class.verify_bundle(JSON.generate(bundle), digest, signing_repo) }.to issuer_mismatch
      end

      it "rejects a proof size not signed by the checkpoint" do
        inclusion = log_entry(bundle).fetch("inclusionProof")
        inclusion["treeSize"] = (inclusion.fetch("treeSize").to_i + 1).to_s

        expect { described_class.verify_bundle(JSON.generate(bundle), digest, signing_repo) }
          .to raise_error(Homebrew::Attestation::InvalidAttestationError, /checkpoint/)
      end

      it "rejects a checkpoint with a line other than the `Timestamp:` line Rekor used to sign" do
        checkpoint = log_entry(bundle).fetch("inclusionProof").fetch("checkpoint")
        checkpoint["envelope"] = checkpoint.fetch("envelope").sub("\n\n", "\nOther: 1\n\n")

        expect { described_class.verify_bundle(JSON.generate(bundle), digest, signing_repo) }
          .to raise_error(Homebrew::Attestation::InvalidAttestationError, /checkpoint does not match/)
      end

      it "rejects a bad inclusion promise signature" do
        promise = entry.inclusion_promise.dup
        promise.setbyte(-1, promise.bytes.fetch(-1) ^ 1)

        expect { verifier.verify_promise(entry.with(inclusion_promise: promise), key) }
          .to raise_error(Homebrew::Attestation::InvalidAttestationError, /inclusion promise/)
      end

      it "rejects an inclusion proof for another root" do
        expect { verifier.verify_inclusion(body, proof.with(encoded_root_hash: ["x" * 32].pack("m0"))) }
          .to raise_error(Homebrew::Attestation::InvalidAttestationError, /inclusion proof/)
      end

      it "rejects a signed checkpoint for another root" do
        expect do
          verifier.verify_checkpoint(proof.with(encoded_root_hash: ["x" * 32].pack("m0")), key_id, key)
        end
          .to raise_error(Homebrew::Attestation::InvalidAttestationError, /checkpoint/)
      end

      it "rejects a signed checkpoint for another tree size" do
        expect { verifier.verify_checkpoint(proof.with(tree_size: proof.tree_size + 1), key_id, key) }
          .to raise_error(Homebrew::Attestation::InvalidAttestationError, /checkpoint/)
      end

      it "rejects a certificate signed by another CA" do
        leaf.sign(OpenSSL::PKey::EC.generate("prime256v1"), "SHA256")

        expect { verifier.verify_certificate(leaf, time) }
          .to raise_error(Homebrew::Attestation::InvalidAttestationError, /Fulcio/)
      end

      it "rejects a certificate outside its validity period" do
        expect { verifier.verify_certificate(leaf, leaf.not_after + 1) }
          .to raise_error(Homebrew::Attestation::InvalidAttestationError, /signing time/)
      end

      it "requires digital signature key usage" do
        leaf.extensions = leaf.extensions.reject { |ext| ext.oid == "keyUsage" }

        expect { verifier.verify_certificate(leaf, time) }
          .to raise_error(Homebrew::Attestation::InvalidAttestationError, /digital signature/)
      end

      it "requires code signing extended key usage" do
        leaf.extensions = leaf.extensions.reject { |ext| ext.oid == "extendedKeyUsage" }

        expect { verifier.verify_certificate(leaf, time) }
          .to raise_error(Homebrew::Attestation::InvalidAttestationError, /code signing/)
      end

      it "verifies the SCT when the precertificate has a stale DER encoding" do
        precertificate = leaf.dup
        allow(leaf).to receive(:dup).and_return(precertificate)
        allow(precertificate).to receive(:to_der).and_return(leaf.to_der)

        expect { verifier.verify_sct(leaf, issuer, time) }.not_to raise_error
      end

      it "requires an embedded SCT" do
        trusted_issuer = issuer
        leaf.extensions = leaf.extensions.reject { |ext| ext.oid == "ct_precert_scts" }

        expect { verifier.verify_sct(leaf, trusted_issuer, time) }
          .to raise_error(Homebrew::Attestation::InvalidAttestationError, /missing SCT/)
      end

      test_each(%w[1.3.6.1.4.1.57264.1.1 1.3.6.1.4.1.57264.1.8]) do |issuer_extension|
        it "accepts the exact GitHub Actions issuer in #{issuer_extension}" do
          replace_issuer(issuer_extension, Homebrew::Attestation::GITHUB_ACTIONS_ISSUER)

          expect { verifier.verify_identity(leaf, policy, time) }.not_to raise_error
        end
      end

      test_each(%w[1.3.6.1.4.1.57264.1.1 1.3.6.1.4.1.57264.1.8].product(%w[
        https://example.com
        https://token.actions.githubusercontent.com.example.com
        https://token.actions.githubusercontent.com@example.com
        https://example.com/https://token.actions.githubusercontent.com
        https://token.actions.githubusercontent.com/extra
      ])) do |(issuer_extension, issuer_url)|
        it "rejects the issuer #{issuer_url} in #{issuer_extension}" do
          replace_issuer(issuer_extension, issuer_url)

          expect { verifier.verify_identity(leaf, policy, time) }
            .to raise_error(Homebrew::Attestation::InvalidAttestationError, /OIDC issuer/)
        end
      end

      test_each_hash({
        "a self-hosted runner"                     => ["1.3.6.1.4.1.57264.1.11", "self-hosted", /runner environment/],
        "a fork"                                   => ["1.3.6.1.4.1.57264.1.12", "https://github.com/fork/homebrew-core",
                                                       /source repository does/],
        "another branch"                           => ["1.3.6.1.4.1.57264.1.14", "refs/heads/other",
                                                       /source repository ref/],
        "a renamed repository with a different ID" => ["1.3.6.1.4.1.57264.1.15", "52855517", /source repository ID/],
        "another owner of the same name"           => ["1.3.6.1.4.1.57264.1.17", "1503513", /owner ID/],
      }) do |signer, (extension_id, value, message)|
        it "rejects a certificate for #{signer}" do
          leaf.extensions = leaf.extensions.reject { |extension| extension.oid == extension_id } +
                            [OpenSSL::X509::Extension.new(extension_id, OpenSSL::ASN1::UTF8String.new(value).to_der)]

          expect { verifier.verify_identity(leaf, policy, time) }
            .to raise_error(Homebrew::Attestation::InvalidAttestationError, message)
        end
      end

      it "requires the runner environment claim" do
        leaf.extensions = leaf.extensions.reject { |extension| extension.oid == "1.3.6.1.4.1.57264.1.11" }

        expect { verifier.verify_identity(leaf, policy, time) }
          .to raise_error(Homebrew::Attestation::InvalidAttestationError, /runner environment/)
      end

      it "rejects a repeated claim" do
        leaf.extensions += [OpenSSL::X509::Extension.new("1.3.6.1.4.1.57264.1.11",
                                                         OpenSSL::ASN1::UTF8String.new("self-hosted").to_der)]

        expect { verifier.verify_identity(leaf, policy, time) }
          .to raise_error(Homebrew::Attestation::InvalidAttestationError, /runner environment/)
      end

      test_each_hash({
        "another workflow"      => "Homebrew/homebrew-core/.github/workflows/tests.yml@refs/heads/main",
        "a pull request"        => "Homebrew/homebrew-core/.github/workflows/dispatch-rebottle.yml@refs/pull/1/merge",
        "a fork"                => "fork/homebrew-core/.github/workflows/dispatch-rebottle.yml@refs/heads/main",
        "a longer workflow URI" => "Homebrew/homebrew-core/.github/workflows/dispatch-rebottle.yml@refs/heads/main/x",
      }) do |signer, workflow|
        it "rejects a certificate signed by #{signer}" do
          leaf.extensions = leaf.extensions.reject { |extension| extension.oid == "subjectAltName" } + [
            OpenSSL::X509::ExtensionFactory.new.create_extension("subjectAltName",
                                                                 "URI:https://github.com/#{workflow}", true),
          ]

          expect { verifier.verify_identity(leaf, policy, time) }
            .to raise_error(Homebrew::Attestation::InvalidAttestationError, /SANs/)
        end
      end

      it "requires the workflow to have run from the source repository ref" do
        leaf.extensions = leaf.extensions.reject { |extension| extension.oid == "1.3.6.1.4.1.57264.1.14" } + [
          OpenSSL::X509::Extension.new("1.3.6.1.4.1.57264.1.14",
                                       OpenSSL::ASN1::UTF8String.new("refs/heads/master").to_der),
        ]

        expect { verifier.verify_identity(leaf, policy, time) }
          .to raise_error(Homebrew::Attestation::InvalidAttestationError, /SANs/)
      end

      it "rejects a DSSE signature over another payload" do
        expect { verifier.verify_dsse(leaf, "#{payload} ", signature) }
          .to raise_error(Homebrew::Attestation::InvalidAttestationError, /DSSE signature/)
      end

      it "rejects a log body for another envelope" do
        expect { verifier.verify_body(body, "#{payload} ", signature, leaf) }
          .to raise_error(Homebrew::Attestation::InvalidAttestationError, /log body/)
      end

      it "requires a SLSA provenance v1 predicate" do
        statement = JSON.parse(payload).merge("predicateType" => "https://slsa.dev/provenance/v0.2")

        expect { verifier.verify_statement(JSON.generate(statement), digest) }
          .to raise_error(Homebrew::Attestation::InvalidAttestationError, /SLSA provenance v1/)
      end

      it "requires an in-toto v1 statement" do
        statement = JSON.parse(payload).merge("_type" => "https://in-toto.io/Statement/v0.1")

        expect { verifier.verify_statement(JSON.generate(statement), digest) }
          .to raise_error(Homebrew::Attestation::InvalidAttestationError, /in-toto v1/)
      end

      test_each([:start, :end]) do |boundary|
        it "requires the certificate authority #{boundary} to cover the integrated time" do
          root = root_with_invalid_boundary(:certificateAuthorities, boundary)
          allow(verifier).to receive(:trusted_root).and_return(root)
          expect { verifier.verify_certificate(leaf, time) }.to raise_error(Homebrew::Attestation::InvalidAttestationError)
        end
      end

      test_each([:tlogs, :ctlogs].product([:start, :end])) do |(kind, boundary)|
        it "requires #{kind} #{boundary} to cover the integrated time" do
          root = root_with_invalid_boundary(kind, boundary)
          allow(verifier).to receive(:trusted_root).and_return(root)
          keys = { tlogs: root.transparency_logs, ctlogs: root.certificate_transparency_logs }.fetch(kind)
          expect { verifier.trusted_key(keys, keys.fetch(-1).log_id, time) }
            .to raise_error(Homebrew::Attestation::InvalidAttestationError)
        end
      end

      it "rejects log integers outside canonical JSON precision" do
        expect { verifier.log_integer((2**53).to_s) }
          .to raise_error(Homebrew::Attestation::InvalidAttestationError, /out of range/)
      end

      it "rejects an unknown log key ID" do
        expect { verifier.trusted_key(verifier.trusted_root.transparency_logs, "x" * 32, time) }
          .to raise_error(Homebrew::Attestation::InvalidAttestationError, /no trusted/)
      end

      it "requires the expected subject digest" do
        expect { verifier.verify_statement(payload, "0" * 64) }
          .to raise_error(Homebrew::Attestation::InvalidAttestationError, /subjects matches/)
      end
    end

    test_each(%w[log_payload log_signature log_certificate]) do |tamper|
      context "with a mismatched #{tamper.tr("_", " ")}" do
        before do
          # Isolate the binding check from the log signatures covering the body.
          allow(verifier).to receive_messages(verify_promise: nil, verify_inclusion: nil)
          logged = JSON.parse(body)
          case tamper
          when "log_payload" then logged.fetch("spec").fetch("payloadHash")["value"] = "0" * 64
          when "log_signature" then logged.fetch("spec").fetch("signatures").fetch(0)["signature"] =
                                      ["other"].pack("m0")
          when "log_certificate" then logged.fetch("spec").fetch("signatures").fetch(0)["verifier"] =
                                        ["other"].pack("m0")
          end
          log_entry(bundle)["canonicalizedBody"] = [JSON.generate(logged)].pack("m0")
        end

        it "rejects the bundle" do
          expect_invalid_bundle
        end
      end
    end

    test_each_hash({
      "backfill"                      => ["0ebfa147cd1a513a86323167ab696a94b490dcd215d6685188bc376bf1313953",
                                          "refs/heads/main", Time.utc(2024, 3, 9)],
      "publish-commit-bottles-master" => ["345e99255a69e9cb188a5a8e6bd8e6f50c334830c8a72877fc6b504c95e5cbd1",
                                          "refs/heads/master", Time.utc(2024, 12, 1)],
    }) do |fixture, (digest, ref, cutoff)|
      context "with a #{fixture} bundle signed after the #{ref} cutoff" do
        subject(:policies) do
          Homebrew::Attestation::Verifier::POLICIES.map do |trusted|
            trusted.with(refs: trusted.refs.merge(ref => cutoff))
          end
        end

        it "rejects the bundle" do
          stub_const("Homebrew::Attestation::Verifier::POLICIES", policies)

          backfill = fixture == "backfill"
          expect { verified_digests(fixture, digest, policies.fetch(backfill ? 1 : 0).repository) }
            .to raise_error(Homebrew::Attestation::InvalidAttestationError, /signed after the #{ref} cutoff/)
        end
      end
    end

    context "with individual verification checks and an altered SCT" do
      before do
        isolate_sct
        leaf.extensions = leaf.extensions.map do |ext|
          next ext if ext.oid != "ct_precert_scts"

          bytes = ext.value_der.dup
          bytes.setbyte(-1, bytes.bytes.fetch(-1) ^ 1)
          OpenSSL::X509::Extension.new(ext.oid, bytes)
        end
      end

      it "rejects a bundle" do
        expect_invalid_certificate
      end
    end

    context "with individual verification checks and a bad checkpoint signature" do
      subject(:checkpoint) do
        proof.checkpoint.sub(/(\S+)\n\z/) do
          signature = corrupt_signature(Regexp.last_match(1))
          "#{signature}\n"
        end
      end

      it "rejects the checkpoint" do
        expect { verifier.verify_checkpoint(proof.with(checkpoint:), key_id, key) }
          .to raise_error(Homebrew::Attestation::InvalidAttestationError, /checkpoint/)
      end
    end

    context "with individual verification checks and an altered SCT signature" do
      before do
        issuer
        leaf.extensions = leaf.extensions.map do |ext|
          next ext if ext.oid != "ct_precert_scts"

          bytes = ext.value_der.dup
          bytes.setbyte(-1, bytes.bytes.fetch(-1) ^ 1)
          OpenSSL::X509::Extension.new(ext.oid, bytes)
        end
      end

      it "rejects the signature" do
        expect { verifier.verify_sct(leaf, issuer, time) }
          .to raise_error(Homebrew::Attestation::InvalidAttestationError, /SCT signature/)
      end
    end

    test_each(%w[shape parsing verification]) do |failure|
      context "when #{failure} fails an installation" do
        subject(:opt_out) { "HOMEBREW_NO_VERIFY_ATTESTATIONS=1" }

        before do
          allow(fake_bottle).to receive(:name).and_return("fakebottle")
          allow(described_class).to receive(:check_formula_attestation) do
            input = { "shape" => "{}", "parsing" => "{" }.fetch(failure) { JSON.generate(bundle) }
            described_class.verify_bundle(input, "0" * 64, signing_repo)
          end
        end

        it "names the opt-out once" do
          aggregate_failures do
            expect { Utils::Attestation.check_attestation(fake_bottle, quiet: true) }
              .to raise_error(CannotInstallFormulaError) { |e| expect(e.message.scan(opt_out)).to eq([opt_out]) }
          end
        end
      end
    end
  end
end
