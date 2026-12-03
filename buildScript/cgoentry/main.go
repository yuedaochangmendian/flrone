// The entry point for the plain c-shared build.
//
// Go requires `-buildmode=c-shared` to build exactly one main package, while
// the bridge lives in the library package `ThroneCore/mobile`. This wrapper is
// the whole c-shared build: importing the mobile package pulls in its //export
// functions and the callback/runtime glue; main itself does nothing.
//
// This is the shipped kernel path: buildScript/build-cshared.sh produces
// deployment/android-cshared/<abi>/libthrone.so and core/build.gradle.kts links
// it through the JNI shim in core/src/main/cpp, so the Kotlin host reaches the
// bridge over the throne_* C ABI and no gomobile/gobind artifact is built.
package main

import _ "ThroneCore/mobile"

func main() {}
