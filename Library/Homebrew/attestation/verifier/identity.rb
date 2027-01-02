# typed: strict
# frozen_string_literal: true

module Homebrew
  module Attestation
    module Verifier
      sig { params(leaf_certificate: OpenSSL::X509::Certificate, policy: Policy, integrated_time: Time).void }
      def self.verify_identity(leaf_certificate, policy, integrated_time)
        verify_oidc_issuer(leaf_certificate)
        # DER is canonical, so a claim must be the expected encoding, exactly once.
        claims = leaf_certificate.extensions.group_by(&:oid).transform_values do |extensions|
          extensions.map(&:value_der)
        end
        repository_url = "https://github.com/#{policy.repository}"
        if policy.workflows.empty?
          # Homebrew names a tap in lower case, whatever case GitHub does.
          source_repositories = claims.fetch(SOURCE_REPOSITORY_EXTENSION, []).map do |source_repository|
            OpenSSL::ASN1.decode(source_repository).value.to_s
          end
          check(source_repositories.one? && repository_url.casecmp?(source_repositories.fetch(0)),
                "source repository does not match")
          return
        end

        {
          "runner environment"         => [RUNNER_ENVIRONMENT_EXTENSION, HOSTED_RUNNER_ENVIRONMENT],
          "source repository"          => [SOURCE_REPOSITORY_EXTENSION, repository_url],
          "source repository ID"       => [SOURCE_REPOSITORY_ID_EXTENSION, policy.repository_id],
          "source repository owner ID" => [SOURCE_REPOSITORY_OWNER_ID_EXTENSION, policy.owner_id],
        }.each do |claim, (extension_id, expected)|
          check(claims[extension_id] == [OpenSSL::ASN1::UTF8String.new(expected).to_der], "#{claim} does not match")
        end
        ref = policy.refs.keys.find do |trusted_ref|
          claims[SOURCE_REPOSITORY_REF_EXTENSION] == [OpenSSL::ASN1::UTF8String.new(trusted_ref).to_der]
        end
        raise InvalidAttestationError, "source repository ref does not match" unless ref

        signing_cutoff = policy.refs[ref]
        check(!signing_cutoff || integrated_time <= signing_cutoff, "signed after the #{ref} cutoff")
        verify_workflow_identity(leaf_certificate, policy, repository_url, ref)
      end

      sig {
        params(leaf_certificate: OpenSSL::X509::Certificate, policy: Policy, repository_url: String, ref: String)
          .void
      }
      private_class_method def self.verify_workflow_identity(leaf_certificate, policy, repository_url, ref)
        alternative_names = leaf_certificate.extensions.find do |extension|
          extension.oid == SUBJECT_ALTERNATIVE_NAME_EXTENSION
        end
        raise InvalidAttestationError, "missing SAN" unless alternative_names

        workflows = policy.workflows.map { |workflow| "#{repository_url}/.github/workflows/#{workflow}@#{ref}" }
        names = OpenSSL::ASN1.decode(alternative_names.value_der)
        check(names.is_a?(OpenSSL::ASN1::Sequence) && names.value.any? do |name|
          name.tag_class == :CONTEXT_SPECIFIC && name.tag == URI_GENERAL_NAME_TAG && workflows.include?(name.value)
        end, "SANs do not match")
      end

      sig { params(leaf_certificate: OpenSSL::X509::Certificate).void }
      private_class_method def self.verify_oidc_issuer(leaf_certificate)
        issuers = leaf_certificate.extensions.filter_map do |extension|
          case extension.oid
          when OIDC_ISSUER_EXTENSION then extension.value_der
          when OIDC_ISSUER_V2_EXTENSION
            issuer_name = OpenSSL::ASN1.decode(extension.value_der)
            issuer_name.value if issuer_name.is_a?(OpenSSL::ASN1::UTF8String)
          end
        end
        check(issuers.any?(GITHUB_ACTIONS_ISSUER), "OIDC issuer does not match")
      end
    end
  end
end
