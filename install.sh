#!/bin/sh
# Installs the `simpilot` command without the menu bar app: ./install.sh [prefix]
set -eu
cd "$(dirname "$0")"
prefix="${1:-$HOME/.local}"
command -v xcodegen >/dev/null || { echo "SimPilot needs XcodeGen: brew install xcodegen" >&2; exit 1; }
xcodegen generate --quiet
build="$(mktemp -d)"
trap 'rm -rf "$build"' EXIT
xcodebuild -quiet -project SimPilot.xcodeproj -target SimPilotCLI -configuration Release \
  SYMROOT="$build" OBJROOT="$build/obj" build
runner="$prefix/share/simpilot/runner"
rm -rf "$runner" "$prefix/bin/simpilot"
mkdir -p "$runner" "$prefix/bin"
cp "$build/Release/simpilot" "$prefix/bin/simpilot"
cp -R Runner/Host Runner/Tests Runner/project.yml "$runner"
xcodegen generate --quiet --spec "$runner/project.yml" --project "$runner"
echo "Installed $prefix/bin/simpilot"
case ":$PATH:" in *":$prefix/bin:"*) ;; *) echo "Add $prefix/bin to your PATH." ;; esac
echo "Tell your agent about it:  simpilot guide >> CLAUDE.md"
echo "or, as a skill:            mkdir -p .claude/skills/simpilot && simpilot guide --skill > .claude/skills/simpilot/SKILL.md"
