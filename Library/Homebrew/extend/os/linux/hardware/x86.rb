# typed: strict
# frozen_string_literal: true

module OS
  module Linux
    module Hardware
      module CPU
        module ClassMethods
          sig { params(family: Integer, cpu_model: Integer).returns(T.nilable(Symbol)) }
          def intel_family(family, cpu_model)
            case family
            when 0x06
              case cpu_model
              when 0x3a, 0x3e then :ivybridge
              when 0x2a, 0x2d then :sandybridge
              when 0x25, 0x2c, 0x2f then :westmere
              when 0x1a, 0x1e, 0x1f, 0x2e then :nehalem
              when 0x17, 0x1d then :penryn
              when 0x0f, 0x16 then :merom
              when 0x0d then :dothan
              when 0x1c, 0x26, 0x27, 0x35, 0x36 then :atom
              when 0x37, 0x4a, 0x4c, 0x4d, 0x5a, 0x5d then :silvermont
              when 0x5c, 0x5f then :goldmont
              when 0x7a then :goldmont_plus
              when 0x86, 0x8a, 0x96, 0x9c then :tremont
              when 0x3c, 0x3f, 0x45, 0x46 then :haswell
              when 0x3d, 0x47, 0x4f, 0x56 then :broadwell
              when 0x4e, 0x5e, 0x8e, 0x9e, 0xa5, 0xa6 then :skylake
              when 0x55 then :skylake_avx512
              when 0x66 then :cannonlake
              when 0x6a, 0x6c, 0x7d, 0x7e then :icelake
              when 0xa7 then :rocketlake
              when 0x8c, 0x8d then :tigerlake
              when 0x97, 0x9a, 0xbe, 0xb7, 0xba, 0xbf, 0xaa, 0xac then :alderlake
              when 0xc5, 0xb5, 0xc6, 0xbd then :arrowlake
              when 0xcc, 0xd5 then :pantherlake
              when 0xad, 0xae then :graniterapids
              when 0xaf then :sierraforest
              when 0xcf, 0x8f then :sapphirerapids
              end
            when 0x0f
              case cpu_model
              when 0x06 then :presler
              when 0x03, 0x04 then :prescott
              end
            end
          end

          sig { params(family: Integer, cpu_model: Integer).returns(T.nilable(Symbol)) }
          def amd_family(family, cpu_model)
            case family
            when 0x06 then :amd_k7
            when 0x0f then :amd_k8
            when 0x10 then :amd_k10
            when 0x11 then :amd_k8_k10_hybrid
            when 0x12 then :amd_k10_llano
            when 0x14 then :bobcat
            when 0x15 then :bulldozer
            when 0x16 then :jaguar
            when 0x17
              case cpu_model
              when 0x30..0x3f, 0x47, 0x60..0x7f, 0x84..0x87, 0x90..0xaf then :zen2
              else :zen
              end
            when 0x18 then :zen
            when 0x19
              case cpu_model
              when ..0x0f, 0x20..0x5f then :zen3
              when 0x10..0x1f, 0x60..0x7f, 0xa0..0xaf then :zen4
              end
            when 0x1a then :zen5
            end
          end

          # See https://github.com/gcc-mirror/gcc/blob/master/gcc/common/config/i386/cpuinfo.h
          sig { params(family: Integer, cpu_model: Integer).returns(T.nilable(Symbol)) }
          def zhaoxin_family(family, cpu_model)
            return if family != 0x07

            case cpu_model
            when 0x3b then :lujiazui
            when 0x5b then :yongfeng
            when 0x6b then :shijidadao
            end
          end
        end
      end
    end
  end
end
