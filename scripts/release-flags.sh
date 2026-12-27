# Read by build.sh and release.sh: flags of a release build, for "${release_flags[@]}".
# They let the linker drop public functions that nobody calls. One of them, in swift-nio, needs
# libswiftCompatibilitySpan.dylib, which macOS 15 does not have, so the program did not start there.
# Package.swift holds swift-collections back for the same reason. Both can go when macOS 15 is no
# longer supported, or when release.sh finds no such library without them.
release_flags=(-Xswiftc -Xfrontend -Xswiftc -internalize-at-link -Xlinker -no_exported_symbols -Xlinker -dead_strip_dylibs)
