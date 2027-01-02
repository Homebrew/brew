# typed: strict
# frozen_string_literal: true

require "rubocops/extend/formula_cop"

module RuboCop
  module Cop
    module FormulaAudit
      # Audits `patch`es in formulae.
      class Patches < FormulaCop
        extend AutoCorrector

        # Keep in sync with `Patch::TYPES` in `Library/Homebrew/patch.rb`.
        PATCH_TYPES = [:unofficial, :backport, :cherry_pick].freeze

        sig { override.params(formula_nodes: FormulaNodes).void }
        def audit_formula(formula_nodes)
          node = formula_nodes.node

          return if (body_node = formula_nodes.body_node).nil?

          external_patches = find_all_blocks(body_node, :patch)
          external_patches.each do |patch_block|
            find_every_method_call_by_name(patch_block, :url).each do |url_node|
              url_string = parameters(url_node).fetch(0)
              sha256_node = find_every_method_call_by_name(patch_block, :sha256).first
              sha256_string = parameters(sha256_node).first if sha256_node
              patch_problems(url_string, sha256_string)
            end
            find_every_method_call_by_name(patch_block, :resolves).each do |resolves_node|
              parameters(resolves_node).each { |arg| resolves_problems(arg) }
            end
            find_every_method_call_by_name(patch_block, :type).each do |type_node|
              parameters(type_node).each { |arg| type_problems(arg) }
            end
          end

          audit_inline_patches(node, body_node)

          patches_node = find_method_def(body_node, :patches)
          return if patches_node.nil?

          legacy_patches = find_strings(patches_node)
          problem "Use the `patch` DSL instead of defining a `patches` method"
          legacy_patches.each { |p| patch_problems(p, nil) }
        end

        private

        sig { params(node: RuboCop::AST::Node, body_node: RuboCop::AST::Node).void }
        def audit_inline_patches(node, body_node)
          source_buf = source_buffer(node)
          inline_patches = find_every_method_call_by_name(body_node, :patch)
          data_patches = inline_patches.select { |patch| patch_data?(patch) }
          patch_end_line_no = source_buf.source_lines.each_with_index.find do |line, index|
            line == "__END__" && index >= node.loc.last_line
          end&.last&.succ

          if patch_end_line_no.nil?
            data_patches.each do |patch|
              offending_node(patch)
              problem "Patch is missing `__END__`"
            end
          elsif data_patches.empty?
            offense_source_range = source_buf.line_range(patch_end_line_no)
            offending_node(node)
            add_offense(offense_source_range, message: "Patch is missing `patch :DATA`") do |corrector|
              # Prefer removing __END__ since this offense is usually hit while dropping old patch
              range = range_between(offense_source_range.begin_pos, source_buf.source_range.end_pos)
              corrector.replace(range_with_surrounding_space(range:, side: :left), "\n")
            end
          end
        end

        sig { params(patch_url_node: RuboCop::AST::Node, sha256_node: T.nilable(RuboCop::AST::Node)).void }
        def patch_problems(patch_url_node, sha256_node)
          patch_url = string_content(patch_url_node)

          if regex_match_group(patch_url_node, %r{https://github\.com/[^/]*/[^/]*/pull})
            problem "Use a commit hash URL rather than an unstable pull request URL: #{patch_url}"
          end

          if regex_match_group(patch_url_node, %r{.*gitlab.*/merge_request.*})
            problem "Use a commit hash URL rather than an unstable merge request URL: #{patch_url}"
          end

          if regex_match_group(patch_url_node, %r{https://github\.com/[^/]*/[^/]*/commit/[a-fA-F0-9]*\.diff})
            problem "GitHub patches should end with .patch, not .diff: #{patch_url}" do |corrector|
              # Replace .diff with .patch, keeping either the closing quote or query parameter start
              correct = patch_url_node.source.to_s.sub(/\.diff(["?])/, '.patch\1')
              corrector.replace(patch_url_node, correct)
              corrector.replace(sha256_node, '""') if sha256_node
            end
          end

          bitbucket_regex = %r{bitbucket\.org/([^/]+)/([^/]+)/commits/([a-f0-9]+)/raw}i
          if regex_match_group(patch_url_node, bitbucket_regex) &&
             (match = patch_url_node.source.to_s.match(bitbucket_regex))
            owner, repo, commit = match.captures
            correct_url = "https://api.bitbucket.org/2.0/repositories/#{owner}/#{repo}/diff/#{commit}"
            problem "Bitbucket patches should use the API URL: #{correct_url}" do |corrector|
              corrector.replace(patch_url_node, %Q("#{correct_url}"))
              corrector.replace(sha256_node, '""') if sha256_node
            end
          end

          # Only .diff passes `--full-index` to `git diff` and there is no documented way
          # to get .patch to behave the same for GitLab.
          if regex_match_group(patch_url_node, %r{.*gitlab.*/commit/[a-fA-F0-9]*\.patch})
            problem "GitLab patches should end with .diff, not .patch: #{patch_url}" do |corrector|
              # Replace .patch with .diff, keeping either the closing quote or query parameter start
              correct = patch_url_node.source.to_s.sub(/\.patch(["?])/, '.diff\1')
              corrector.replace(patch_url_node, correct)
              corrector.replace(sha256_node, '""') if sha256_node
            end
          end

          gh_patch_param_pattern = %r{https?://github\.com/.+/.+/(?:commit|pull)/[a-fA-F0-9]*.(?:patch|diff)}
          if regex_match_group(patch_url_node, gh_patch_param_pattern) && !patch_url.match?(/\?full_index=\w+$/)
            problem "GitHub patches should use the full_index parameter: #{patch_url}?full_index=1" do |corrector|
              correct = patch_url_node.source.to_s.sub(/"$/, '?full_index=1"')
              corrector.replace(patch_url_node, correct)
              corrector.replace(sha256_node, '""') if sha256_node
            end
          end

          check_patch_url(patch_url_node, patch_url)

          if regex_match_group(patch_url_node, %r{^http://trac\.macports\.org})
            problem "Patches from MacPorts Trac should be https://, not http: #{patch_url}" do |corrector|
              corrector.replace(patch_url_node,
                                patch_url_node.source.to_s.sub(%r{\A"http://}, '"https://'))
            end
          end

          return unless regex_match_group(patch_url_node, %r{^http://bugs\.debian\.org})

          problem "Patches from Debian should be https://, not http: #{patch_url}" do |corrector|
            corrector.replace(patch_url_node,
                              patch_url_node.source.to_s.sub(%r{\A"http://}, '"https://'))
          end
        end

        sig { params(patch_url_node: RuboCop::AST::Node, patch_url: String).void }
        def check_patch_url(patch_url_node, patch_url)
          gh_patch_patterns = Regexp.union([%r{/raw\.github\.com/},
                                            %r{/raw\.githubusercontent\.com/},
                                            %r{gist\.github\.com/raw},
                                            %r{gist\.github\.com/.+/raw},
                                            %r{gist\.githubusercontent\.com/.+/raw}])
          if regex_match_group(patch_url_node, gh_patch_patterns) && !patch_url.match?(%r{/[a-fA-F0-9]{6,40}/})
            problem "GitHub/Gist patches should specify a revision: #{patch_url}"
          end

          gh_patch_diff_pattern =
            %r{https?://patch-diff\.githubusercontent\.com/raw/.+/.+/pull/.+\.(?:diff|patch)}
          if regex_match_group(patch_url_node, gh_patch_diff_pattern)
            problem "Use a commit hash URL rather than patch-diff: #{patch_url}"
          end

          return unless regex_match_group(patch_url_node, %r{macports/trunk})

          problem "MacPorts patches should specify a revision instead of trunk: #{patch_url}"
        end

        sig { params(node: RuboCop::AST::Node).void }
        def resolves_problems(node)
          unless node.str_type?
            offending_node(node)
            problem "`resolves` should be passed identifier strings (CVE/GHSA/OSV id or issue URL)"
            return
          end

          value = string_content(node)
          return if value.match?(/\ACVE-\d{4}-\d{4,}\z/)
          return if value.match?(/\AGHSA(-[23456789cfghjmpqrvwx]{4}){3}\z/)
          return if value.match?(/\AOSV-\d{4}-\d+\z/)
          return if value.match?(%r{\Ahttps?://})

          offending_node(node)
          if (m = value.match(/\ACVE-?(\d{4})-(\d{4,})\z/i))
            corrected = "CVE-#{m[1]}-#{m[2]}"
            problem "`resolves` should use the canonical CVE format: #{corrected}" do |corrector|
              corrector.replace(node, corrected.inspect)
            end
          else
            problem "`resolves` should be a CVE/GHSA/OSV identifier or issue URL, got: #{value.inspect}"
          end
        end

        sig { params(node: RuboCop::AST::Node).void }
        def type_problems(node)
          return if node.sym_type? && PATCH_TYPES.include?(T.cast(node, RuboCop::AST::SymbolNode).value)

          offending_node(node)
          patch_types = PATCH_TYPES.map(&:inspect).join(", ")
          problem "Patch `type` should be one of: #{patch_types}"
        end

        def_node_search :patch_data?, <<~AST
          {(send nil? :patch (:sym :DATA) _?)
           (send nil? :patch (:sym _) (:sym :DATA))}
        AST
      end
    end
  end
end
