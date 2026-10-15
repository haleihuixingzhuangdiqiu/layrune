#!/bin/bash
# Builds an unbundled QA executable inside .noindex. --run is explicit; default only builds.
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/.." && pwd)"
run_dir="$project_dir/work/.noindex/ai-review"
mkdir -p "$run_dir"
core_dir="$project_dir/Sources/FigmaWorkbenchCore"
# Use the actual production types/styles without compiling unrelated app business logic.
python3 - "$project_dir" "$run_dir" <<'PY'
from pathlib import Path
import sys
root, out = map(Path, sys.argv[1:])
def definition(path, start, end):
    text = (root / path).read_text()
    return text.split(start, 1)[1].split(end, 1)[0]
platform = 'public enum DevPlatform' + definition('Sources/FigmaWorkbenchCore/Models.swift', 'public enum DevPlatform', '\npublic enum WorkStatus')
(out / 'ProductionPlatform.swift').write_text('import Foundation\n' + platform)
style = 'enum FigmanStyle' + definition('Sources/FigmaWorkbench/SectionBoardView.swift', 'enum FigmanStyle', '\nenum SectionPresentation')
button = 'struct FigmanPrimaryButtonStyle' + definition('Sources/FigmaWorkbench/WorkbenchView.swift', 'struct FigmanPrimaryButtonStyle', '\nprivate struct ConnectionSheet')
(out / 'ProductionStyles.swift').write_text('import AppKit\nimport SwiftUI\nimport FigmaWorkbenchCore\n' + style + '\n' + button)
PY
swiftc -emit-module -emit-library -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx14.0" \
  -module-cache-path "$run_dir/module-cache" -module-name FigmaWorkbenchCore \
  -emit-module-path "$run_dir/FigmaWorkbenchCore.swiftmodule" -o "$run_dir/libFigmaWorkbenchCore.dylib" \
  "$core_dir/Localization.swift" "$core_dir/AIOrganization.swift" "$core_dir/AIOrganizationClient.swift" \
  "$core_dir/AIChat.swift" "$core_dir/CredentialStore.swift" "$run_dir/ProductionPlatform.swift"
swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx14.0" \
  -module-cache-path "$run_dir/module-cache" -I "$run_dir" -L "$run_dir" -lFigmaWorkbenchCore \
  -Xlinker -rpath -Xlinker "$run_dir" \
  "$project_dir/Sources/FigmaWorkbench/AIOrganizationController.swift" \
  "$project_dir/Sources/FigmaWorkbench/AIOrganizationSettingsDraft.swift" \
  "$project_dir/Sources/FigmaWorkbench/AIOrganizationViews.swift" \
  "$project_dir/Sources/FigmaWorkbench/AIChatController.swift" \
  "$project_dir/Sources/FigmaWorkbench/AIChatViews.swift" \
  "$project_dir/Sources/FigmaWorkbench/SheetLayout.swift" "$run_dir/ProductionStyles.swift" \
  "$project_dir/scripts/preview-ai-organization-native.swift" -o "$run_dir/figman-ai-review-qa"
printf '%s\n' "Built synthetic native QA: $run_dir/figman-ai-review-qa"
if [[ "${1:-}" == "--run" ]]; then
  FIGMAN_LANGUAGE="${FIGMAN_LANGUAGE:-en}" "$run_dir/figman-ai-review-qa" "$run_dir"
fi
