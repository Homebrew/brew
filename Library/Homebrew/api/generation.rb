# typed: strict
# frozen_string_literal: true

module Homebrew
  module API
    # Shared package loading and serialisation for the public and internal API generators.
    module Generation
      include ::Utils::Output::Mixin

      PackageData = T.type_alias { T::Hash[String, T::Hash[String, T.anything]] }

      private

      sig {
        params(tap: Tap, executables: T::Hash[String, T::Array[String]], include_compiler_variations: T::Boolean,
               _block: T.proc.params(formula: ::Formula, data: T::Hash[String, T.anything]).void).returns(PackageData)
      }
      def formula_data(tap, executables, include_compiler_variations: false, &_block)
        tap.formula_names.to_h do |name|
          formula = Formulary.factory(name)
          name = formula.name
          data = formula.to_hash_with_variations(include_compiler_variations:)
          data["executables"] = executables[name] if executables.key?(name)
          yield formula, data
          [name, data]
        rescue
          onoe "Error while generating data for formula '#{name}'."
          raise
        end
      end

      sig {
        params(tap: Tap, _block: T.nilable(T.proc.params(name: String, data: T::Hash[String, T.anything]).void))
          .returns(PackageData)
      }
      def cask_data(tap, &_block)
        files = tap.cask_files
        files.group_by(&:stem).each do |token, paths|
          raise "#{token} has both Ruby and JSON definitions." if paths.map(&:extname).uniq.length > 1
        end
        files.to_h do |path|
          cask = ::Cask::CaskLoader.from_path(path)
          data = cask.to_hash_with_variations
          yield cask.token, data if block_given?
          [cask.token, data]
        rescue
          onoe "Error while generating data for cask '#{path.stem}'."
          raise
        end
      end

      sig { params(type: String, name: String, data: T::Hash[String, T.anything], template: String).void }
      def write_package_page(type, name, data, template)
        File.write("_data/#{type}/#{name.tr("+", "_")}.json", "#{JSON.pretty_generate(data)}\n")
        File.write("api/#{type}/#{name}.json", template)
        redirect = "redirect_from: /formula-linux/#{name}\n" if type == "formula"
        File.write("#{type}/#{name}.html", <<~EOS)
          ---
          title: '#{name}'
          layout: #{type}
          #{redirect}---
          {{ content }}
        EOS
      end

      sig { params(formulae: PackageData, bottle_tag: ::Utils::Bottles::Tag).returns(PackageData) }
      def serialise_formulae(formulae, bottle_tag)
        formulae.transform_values do |hash|
          Formula::FormulaStructGenerator.generate_formula_struct_hash(hash, bottle_tag:).serialize(bottle_tag:)
        end
      end

      sig { params(casks: PackageData, bottle_tag: ::Utils::Bottles::Tag).returns(PackageData) }
      def serialise_casks(casks, bottle_tag)
        casks.transform_values do |hash|
          Cask::CaskStructGenerator.generate_cask_struct_hash(hash, bottle_tag:).serialize
        end
      end
    end
  end
end
