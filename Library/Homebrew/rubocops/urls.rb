# typed: strict
# frozen_string_literal: true

require "rubocops/extend/formula_cop"
require "rubocops/shared/url_helper"

module RuboCop
  module Cop
    module FormulaAudit
      # This cop audits `url`s and `mirror`s in formulae.
      class Urls < FormulaCop
        include UrlHelper
        extend AutoCorrector

        sig { override.params(formula_nodes: FormulaNodes).void }
        def audit_formula(formula_nodes)
          return if (body_node = formula_nodes.body_node).nil?

          urls = find_every_func_call_by_name(body_node, :url)
          mirrors = find_every_func_call_by_name(body_node, :mirror)

          # Identify livecheck URLs, to skip some checks for them
          livecheck_urls = []
          find_every_func_call_by_name(body_node, :livecheck).each do |livecheck_node|
            livecheck_url = find_every_func_call_by_name(livecheck_node.parent, :url).first
            next unless livecheck_url

            livecheck_url_argument = parameters(livecheck_url).first
            next unless livecheck_url_argument
            next if livecheck_url_argument.type == :sym

            livecheck_urls << string_content(livecheck_url_argument)
          end

          audit_url(:formula, urls, mirrors, livecheck_urls:)
          audit_archive_urls(urls + mirrors, livecheck_urls:)

          return if formula_tap != "homebrew-core"

          # Check for binary URLs
          binary_package_pattern = /(?:darwin|macos|osx)/i
          github_pattern = %r{^https://github\.com/[\w-]+/[\w.-]+/(.*)$}i
          audit_urls(urls, binary_package_pattern) do |match, url|
            next if formula_name.include?(match.to_s.downcase)
            next if url.match?(/.(patch|diff)(\?full_index=1)?$/)
            next if url.match(github_pattern)&.then do |match_data|
              # For GitHub URLs, the username and repository name have no
              # bearing on whether a file is a binary package. We'll extract the
              # remainder of the URL and match against the binary pattern.
              # See: https://github.com/Homebrew/brew/pull/23236
              !match_data[1].match?(binary_package_pattern)
            end
            next if tap_style_exception? :not_a_binary_url_prefix_allowlist
            next if tap_style_exception? :binary_bootstrap_formula_urls_allowlist

            problem "#{url} looks like a binary package, not a source archive; " \
                    "homebrew/core is source-only."
          end
        end
      end

      # This cop makes sure that `url`s use HTTPS.
      class HttpUrls < FormulaCop
        extend AutoCorrector

        sig { override.params(formula_nodes: FormulaNodes).void }
        def audit_formula(formula_nodes)
          return if (body_node = formula_nodes.body_node).nil?
          return if formula_tap != "homebrew-core"
          # TODO: Remove the deprecated/disabled check after homebrew/core has no more
          # deprecated/disabled formulae using http:// URLs
          return if method_called_ever?(body_node, :deprecate!) || method_called_ever?(body_node, :disable!)

          # Identify livecheck URLs, to skip checking them
          livecheck_urls = []
          find_every_func_call_by_name(body_node, :livecheck).each do |livecheck_node|
            livecheck_url = find_every_func_call_by_name(livecheck_node.parent, :url).first
            next unless livecheck_url

            livecheck_url_argument = parameters(livecheck_url).first
            next unless livecheck_url_argument
            next if livecheck_url_argument.type == :sym

            livecheck_urls << string_content(livecheck_url_argument)
          end

          find_every_func_call_by_name(body_node, :url).each do |url_node|
            url_string_node = parameters(url_node).first
            next unless url_string_node

            url_string = string_content(url_string_node)
            next unless url_string.start_with?("http://")
            next if livecheck_urls.include?(url_string)

            offending_node(url_string_node)
            problem "Formulae in homebrew/core should not use http:// URLs" do |corrector|
              corrector.replace(url_string_node.source_range, url_string_node.source.sub("http://", "https://"))
            end
          end
        end
      end

      # This cop makes sure that the correct format for PyPI URLs is used.
      class PyPiUrls < FormulaCop
        sig { override.params(formula_nodes: FormulaNodes).void }
        def audit_formula(formula_nodes)
          return if (body_node = formula_nodes.body_node).nil?

          urls = find_every_func_call_by_name(body_node, :url)
          mirrors = find_every_func_call_by_name(body_node, :mirror)
          urls += mirrors

          # Check pypi URLs
          pypi_pattern = %r{^https?://pypi\.python\.org/}
          audit_urls(urls, pypi_pattern) do |_, url|
            problem "Use the \"Source\" URL found on the PyPI downloads page (#{get_pypi_url(url)})"
          end

          # Require long files.pythonhosted.org URLs
          pythonhosted_pattern = %r{^https?://files\.pythonhosted\.org/packages/source/}
          audit_urls(urls, pythonhosted_pattern) do |_, url|
            problem "Use the \"Source\" URL found on the PyPI downloads page (#{get_pypi_url(url)})"
          end
        end

        sig { params(url: String).returns(String) }
        def get_pypi_url(url)
          package_file = File.basename(url)
          package_name = package_file[/^(.+)-[a-z0-9.]+$/, 1] || package_file
          "https://pypi.org/project/#{package_name}/#files"
        end
      end

      # This cop makes sure that git URLs have a `revision`.
      class GitUrls < FormulaCop
        sig { override.params(formula_nodes: FormulaNodes).void }
        def audit_formula(formula_nodes)
          return if (body_node = formula_nodes.body_node).nil?
          return if formula_tap != "homebrew-core"

          find_method_calls_by_name(body_node, :url).each do |url|
            next unless string_content(parameters(url).fetch(0)).match?(/\.git$/)
            next if url_has_revision?(parameters(url).fetch(-1))

            offending_node(url)
            problem "Formulae in homebrew/core should specify a revision for Git URLs"
          end
        end

        def_node_matcher :url_has_revision?, <<~EOS
          (hash <(pair (sym :revision) str) ...>)
        EOS
      end
    end

    module FormulaAuditStrict
      # This cop makes sure that git URLs have a `tag`.
      class GitUrls < FormulaCop
        sig { override.params(formula_nodes: FormulaNodes).void }
        def audit_formula(formula_nodes)
          return if (body_node = formula_nodes.body_node).nil?
          return if formula_tap != "homebrew-core"

          find_method_calls_by_name(body_node, :url).each do |url|
            next unless string_content(parameters(url).fetch(0)).match?(/\.git$/)
            next if url_has_tag?(parameters(url).fetch(-1))

            offending_node(url)
            problem "Formulae in homebrew/core should specify a tag for Git URLs"
          end
        end

        def_node_matcher :url_has_tag?, <<~EOS
          (hash <(pair (sym :tag) str) ...>)
        EOS
      end
    end
  end
end
