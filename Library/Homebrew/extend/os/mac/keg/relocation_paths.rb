# typed: strict
# frozen_string_literal: true

module OS
  module Mac
    module Keg
      sig { returns(::Keg::Relocation) }
      def prepare_relocation_to_locations
        relocation = super

        brewed_perl = runtime_dependencies&.any? do |dep|
          dep = T.cast(dep, T::Hash[String, T.untyped])
          dep["full_name"] == "perl" && dep["declared_directly"]
        end
        perl_path = if brewed_perl || name == "perl"
          "#{HOMEBREW_PREFIX}/opt/perl/bin/perl"
        elsif tab.built_on.present? &&
              (preferred_perl_version = tab.built_on&.[]("preferred_perl")&.presence) &&
              preferred_perl_version.match?(/^\d+\.\d+$/) &&
              (perl_path = "/usr/bin/perl#{preferred_perl_version}") &&
              File.exist?(perl_path)
          perl_path
        else
          "/usr/bin/perl#{MacOS.preferred_perl_version}"
        end
        relocation.add_replacement_pair(:perl, ::Keg::PERL_PLACEHOLDER, perl_path)

        if (openjdk = openjdk_dep_name_if_applicable)
          openjdk_path = HOMEBREW_PREFIX/"opt"/openjdk/"libexec/openjdk.jdk/Contents/Home"
          relocation.add_replacement_pair(:java, ::Keg::JAVA_PLACEHOLDER, openjdk_path.to_s)
        end

        relocation
      end

      sig { returns(String) }
      def recursive_fgrep_args
        # Don't recurse into symlinks; the man page says this is the default, but
        # it's wrong. -O is a BSD-grep-only option.
        "-lrO"
      end
    end
  end
end
