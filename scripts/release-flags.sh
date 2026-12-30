# Read by build.sh, build-app.sh and release.sh: flags of a release build, for "${release_flags[@]}".
# They let the linker drop public functions that nobody calls. One of them, in swift-nio, needs
# libswiftCompatibilitySpan.dylib, which macOS 15 does not have, so the program did not start there.
# Package.swift holds swift-collections back for the same reason. Both can go when macOS 15 is no
# longer supported, or when release.sh finds no such library without them.
release_flags=(-Xswiftc -Xfrontend -Xswiftc -internalize-at-link -Xlinker -no_exported_symbols -Xlinker -dead_strip_dylibs)

# Every program in a folder runs on Apple silicon without Rosetta.
check_native() {
  local file
  while IFS= read -r -d '' file; do
    [[ $(file -b "$file") != *Mach-O* || " $(lipo -archs "$file") " == *" arm64 "* ]] || fail "$file is only for Intel"
  done < <(find "$1" -type f -print0)
}

# The Intel half is looked at but never started here: under Rosetta macOS tells the person that the app is outdated.
# For a program that goes to other Macs, before it is signed: universal, for macOS 15, with only what every macOS has.
# The caller has a function fail.
prepare_program() {
  local program=$1 path arch others oldest
  [ "$(lipo -archs "$program" | tr ' ' '\n' | sort | xargs)" = "arm64 x86_64" ] || fail "$program is not for Intel and Apple silicon"
  # It looks for libraries nowhere else, such as in Xcode.
  otool -l "$program" | awk '$1 == "path" && $2 != "/usr/lib/swift" {print $2}' | sort -u | while read -r path; do
    install_name_tool -delete_rpath "$path" "$program" 2>/dev/null
  done
  for arch in arm64 x86_64; do
    others=$(otool -arch "$arch" -L "$program" | awk 'NR > 1 && $1 !~ "^(/usr/lib|/System)/" {print $1}')
    [ -z "$others" ] || fail "$arch needs a library that is not a part of every macOS: $others"
    oldest=$(otool -arch "$arch" -l "$program" | awk '$1 == "minos" {print $2}')
    [ "$oldest" = 15.0 ] || fail "$arch of $program is for macOS $oldest, not 15.0"
  done
  strip -S "$program"
}
