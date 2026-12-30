# 在项目根目录由构建和测试脚本共同加载。
cache_dir="${SWIFT_MODULE_CACHE_PATH:-$PWD/build/ModuleCache}"
mkdir -p build "$cache_dir"
swift_flags=(-swift-version 5 -sdk "$(xcrun --sdk macosx --show-sdk-path)"
    -target arm64-apple-macosx13.0 -whole-module-optimization
    -module-cache-path "$cache_dir")

# 部分 Command Line Tools 版本同时装了两份相同的 SwiftBridging 定义。
# 只对本次编译隐藏重复文件，不改动系统开发工具。
swift_headers="$(xcode-select -p)/usr/include/swift"
if [[ -f "$swift_headers/module.modulemap" && -f "$swift_headers/bridging.modulemap" ]] &&
    grep -q '^module SwiftBridging ' "$swift_headers/bridging.modulemap" &&
    cmp -s <(sed '/^\/\//d' "$swift_headers/module.modulemap") <(sed '/^\/\//d' "$swift_headers/bridging.modulemap"); then
    : > build/empty.modulemap
    printf '{"version":0,"roots":[{"type":"file","name":"%s/module.modulemap","external-contents":"%s/build/empty.modulemap"}]}\n' \
        "$swift_headers" "$PWD" > build/clt-overlay.json
    swift_flags+=(-vfsoverlay "$PWD/build/clt-overlay.json")
fi
