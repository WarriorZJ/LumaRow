#!/bin/bash
# 用独立进程和临时会话验证组件，不安装应用或操作实际播放器。
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/swift-env.sh
sources=()
for source in Sources/LumaRow/*.swift; do
    if [[ "$source" != */main.swift ]]; then sources+=("$source"); fi
done
xcrun swiftc "${swift_flags[@]}" "$@" "${sources[@]}" scripts/WidgetChecks.swift -o build/LumaRowWidgetChecks
build/LumaRowWidgetChecks
