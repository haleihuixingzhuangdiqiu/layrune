#!/bin/bash
# Isolated native controller/review regression. No app bundle, real credential, persistent
# preferences, external network call or visible window is created by this harness.
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/.." && pwd)"
run_dir="$(mktemp -d /private/tmp/figman-ai-native-regression.XXXXXX)"
trap 'rm -rf "$run_dir"' EXIT
export FIGMAN_LANGUAGE=en
core_dir="$project_dir/Sources/FigmaWorkbenchCore"
swiftc -emit-module -emit-library -parse-as-library -swift-version 5 \
  -module-cache-path "$run_dir/module-cache" -module-name FigmaWorkbenchCore \
  -emit-module-path "$run_dir/FigmaWorkbenchCore.swiftmodule" -o "$run_dir/libFigmaWorkbenchCore.dylib" \
  "$core_dir/Localization.swift" "$core_dir/AIOrganization.swift" "$core_dir/AIOrganizationClient.swift" \
  "$core_dir/AIChat.swift" "$core_dir/CredentialStore.swift"
swiftc -parse-as-library -swift-version 5 -module-cache-path "$run_dir/module-cache" \
  -I "$run_dir" -L "$run_dir" -lFigmaWorkbenchCore -Xlinker -rpath -Xlinker "$run_dir" \
  "$project_dir/Sources/FigmaWorkbench/AIOrganizationController.swift" \
  "$project_dir/Sources/FigmaWorkbench/AIOrganizationSettingsDraft.swift" \
  "$project_dir/scripts/verify-ai-organization-native.swift" -o "$run_dir/verify-ai-organization-native"
"$run_dir/verify-ai-organization-native"
