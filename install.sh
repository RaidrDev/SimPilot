#!/bin/sh
# Builds and installs `simpilot`: ./install.sh [prefix]
set -eu
cd "$(dirname "$0")"
prefix="${1:-$HOME/.local}"
swift build -c release --quiet
runner="$prefix/share/simpilot/runner"
rm -rf "$runner" "$prefix/bin/simpilot"
mkdir -p "$runner" "$prefix/bin"
cp "$(swift build -c release --show-bin-path)/simpilot" "$prefix/bin/simpilot"
cp -R Runner/Host Runner/Tests Runner/SimPilotRunner.xcodeproj "$runner"
echo "Installed $prefix/bin/simpilot"
case ":$PATH:" in *":$prefix/bin:"*) ;; *) echo "Add $prefix/bin to your PATH." ;; esac
echo "Tell your agent about it:  simpilot guide >> CLAUDE.md"
echo "or, as a skill:            mkdir -p .claude/skills/simpilot && simpilot guide --skill > .claude/skills/simpilot/SKILL.md"
