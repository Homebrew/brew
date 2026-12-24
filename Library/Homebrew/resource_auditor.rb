# typed: strict
# frozen_string_literal: true

require "utils/path"
require "utils/svn"

module Homebrew
  # Auditor for checking common violations in {Resource}s.
  class ResourceAuditor
    include Utils::Curl

    @curl_deps = T.let(nil, T.nilable(T::Array[String]))

    sig { returns(T.nilable(String)) }
    attr_reader :name

    sig { returns(T.nilable(Version)) }
    attr_reader :version

    sig { returns(T.nilable(Checksum)) }
    attr_reader :checksum

    sig { returns(T.nilable(String)) }
    attr_reader :url

    sig { returns(T::Array[String]) }
    attr_reader :mirrors

    sig { returns(T.nilable(T.any(T::Class[AbstractDownloadStrategy], Symbol))) }
    attr_reader :using

    sig { returns(T::Hash[Symbol, T.untyped]) }
    attr_reader :specs

    sig { returns(T.nilable(Resource::Owner)) }
    attr_reader :owner

    sig { returns(Symbol) }
    attr_reader :spec_name

    sig { returns(T::Array[String]) }
    attr_reader :problems

    sig {
      params(
        resource:          T.any(Resource, SoftwareSpec),
        spec_name:         Symbol,
        online:            T.nilable(T::Boolean),
        strict:            T.nilable(T::Boolean),
        only:              T.nilable(T::Array[String]),
        except:            T.nilable(T::Array[String]),
        core_tap:          T.nilable(T::Boolean),
        use_homebrew_curl: T::Boolean,
      ).void
    }
    def initialize(resource, spec_name, online: nil, strict: nil, only: nil, except: nil, core_tap: nil,
                   use_homebrew_curl: false)
      @name     = T.let(resource.name, T.nilable(String))
      @version  = T.let(resource.version, T.nilable(Version))
      @checksum = T.let(resource.checksum, T.nilable(Checksum))
      @url      = T.let(resource.url&.to_s, T.nilable(String))
      @mirrors  = T.let(resource.mirrors, T::Array[String])
      @using    = T.let(resource.using, T.nilable(T.any(T::Class[AbstractDownloadStrategy], Symbol)))
      @specs    = T.let(resource.specs, T::Hash[Symbol, T.untyped])
      @owner    = T.let(resource.owner, T.nilable(Resource::Owner))
      @spec_name = spec_name
      @online    = online
      @strict    = strict
      @only      = only
      @except    = except
      @core_tap  = core_tap
      @use_homebrew_curl = use_homebrew_curl
      @problems = T.let([], T::Array[String])
    end

    sig { returns(ResourceAuditor) }
    def audit
      only_audits = @only
      except_audits = @except

      methods.map(&:to_s).grep(/^audit_/).each do |audit_method_name|
        name = audit_method_name.delete_prefix("audit_")
        next if only_audits&.exclude?(name)
        next if except_audits&.include?(name)

        send(audit_method_name)
      end

      self
    end

    sig { params(text: String).void }
    def problem(text)
      @problems << text
    end

    private

    sig { returns(Resource::Owner) }
    def owner!
      owner || raise("ResourceAuditor owner is nil")
    end

    sig { returns(String) }
    def url!
      url || raise("ResourceAuditor URL is nil")
    end
  end

  require_relative "resource_auditor/urls"
  require_relative "resource_auditor/checks"
end
