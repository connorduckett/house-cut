#!/bin/bash
# Type-checks the app without building it and prints errors, one per line.
cd "$(dirname "$0")/.."; . scripts/env.sh; mkdir -p build/check; F="-swift-version 5 -target arm64-apple-macosx26.0 -diagnostic-style=llvm -module-cache-path build/check/cache"
printf 'module CLame { header "%s/Sources/CLame/include/lame.h" export * }\n' "$PWD" > build/check/module.modulemap
if [ -z "$(find build/check/HouseCutKit.swiftmodule -newer Sources/HouseCutKit -maxdepth 0 2>/dev/null)" ] || [ -n "$(find Sources/HouseCutKit -name '*.swift' -newer build/check/HouseCutKit.swiftmodule)" ]; then
  swiftc $F -emit-module -module-name HouseCutKit -emit-module-path build/check/HouseCutKit.swiftmodule -I build/check Sources/HouseCutKit/*.swift 2>&1 | grep "error:" | sed "s|$PWD/||" | sort -u; fi
swiftc $F -typecheck -module-name HouseCut -I build/check Sources/HouseCut/*.swift 2>&1 | grep "error:" | sed "s|$PWD/||" | sort -u | cut -c1-260
