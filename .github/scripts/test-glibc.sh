#!/bin/bash
# Run only in the disposable Ubuntu 22.04 test-bot containers.
set -euo pipefail

default=/home/linuxbrew/.linuxbrew
[[ -f /.dockerenv && "$(brew --prefix)" == "${default}" ]]
[[ "$(getconf GNU_LIBC_VERSION)" == "glibc 2.35" ]]

# Move the checkout with the installation so no reference to the original
# Cellar, loader or cache can accidentally work. Restore it for test-bot.
hidden="$(mktemp -d /home/linuxbrew/hidden.XXXXXXXX)"
mv "${default}" "${hidden}/brew"
trap 'mv -T "${hidden}/brew" "${default}"' EXIT

for formula in glibc glibc@2.17
do
  # Both loaders use etc/ld.so.cache, so give each a fresh 25-byte prefix.
  prefix="$(mktemp -d /home/linuxbrew/XXXXXXXXX)"
  echo "Testing ${formula} at ${prefix}"
  mkdir "${prefix}/bin"
  ln -s "${hidden}/brew/Homebrew/bin/brew" "${prefix}/bin/brew"
  export PATH="${prefix}/bin:/usr/bin:/bin:/usr/sbin:/sbin"
  [[ "$(brew --prefix)" == "${prefix}" && "$(brew --cellar)" == "${prefix}/Cellar" ]]

  keg="${prefix}/opt/${formula}"
  if [[ "${formula}" == glibc ]]
  then
    # zstd needs GLIBC_2.38 and is itself a dependency of GCC.
    (
      trap 'sudo -n chmod a+x /usr/bin/{gcc,g++,make}' EXIT
      sudo -n chmod a-x /usr/bin/{gcc,g++,make}
      [[ ! -x /usr/bin/cc && ! -x /usr/bin/clang ]]
      brew install --no-ask zstd
      [[ ! -e "${prefix}/opt/gcc" && ! -e /tmp/homebrew/bin/gcc ]]
      [[ "${prefix}/lib/ld.so" -ef "${keg}/bin/ld.so" ]]
      readelf --version-info "${prefix}/bin/zstd" | grep -F 'Name: GLIBC_2.38 '
      echo test | zstd -q | zstd -qd | grep -Fx test
    )
    "${keg}/bin/ld.so" --list-diagnostics | tr -s / |
      grep -Fx "path.system_dirs[0x0]=\"$(realpath "${keg}")/lib/\""
  else
    brew install --no-ask "${formula}"
    [[ ! -e "${prefix}/opt/glibc" && ! -e "${prefix}/opt/gcc" ]]
  fi

  for installed in "${prefix}"/Cellar/*/*
  do
    jq -e '.poured_from_bottle == true' "${installed}/INSTALL_RECEIPT.json"
  done
  jq -e --arg default "${default}" '
    .relocated_build_prefix == $default and (.relocated_files | index("lib/libc.a") != null)
  ' "${keg}/INSTALL_RECEIPT.json"
  brew linkage --test "${formula}"
  brew test "${formula}"
  loader=("${keg}"/lib/ld-linux-*.so.*)
  libc="$("${loader[0]}" --list "${keg}/bin/locale" | awk '/libc\.so\.6 =>/ { print $3 }')"
  [[ "${libc}" -ef "${keg}/lib/libc.so.6" ]]
  LC_ALL=en_US.UTF-8 "${keg}/bin/locale" charmap | grep -Fx UTF-8

  # Link with the keg's startup files and libc.a. The host compiler is
  # needed only for this probe, after the bottle-only installation.
  lib="${keg}/lib"
  cc -static -nostdlib -no-pie -isystem "${keg}/include" -L"${lib}" \
    "${lib}/crt1.o" "${lib}/crti.o" -x c - -x none \
    -Wl,--start-group -ldl -lc -lgcc -lgcc_eh -Wl,--end-group "${lib}/crtn.o" \
    -o "${prefix}/probe" <<'C'
#include <dlfcn.h>
int main(void) {
  return dlopen("libbrewprobe.so.1", RTLD_NOW) == 0;
}
C
  cc -shared -nostdlib -Wl,-soname,libbrewprobe.so.1 -x c /dev/null -o "${prefix}/libbrewprobe.so.1"
  # The library is outside the search path until this loader's cache lists it.
  if "${prefix}/probe"
  then
    exit 1
  fi
  "${keg}/sbin/ldconfig" -X -f /dev/null "${prefix}"
  "${prefix}/probe"
done
