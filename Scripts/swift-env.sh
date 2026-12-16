# Use the active Xcode SDK, including on systems with older Command Line Tools.
developer="$(xcode-select -p)"
if [[ -d "$developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk" ]]; then
    export SDKROOT="$developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
    export PATH="$developer/Toolchains/XcodeDefault.xctoolchain/usr/bin:$PATH"
fi
export CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
mkdir -p "$CLANG_MODULE_CACHE_PATH"
