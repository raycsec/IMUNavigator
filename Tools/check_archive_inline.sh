#!/bin/bash
set -euo pipefail
binary=$(mktemp -d)
trap 'rm -rf "$binary"' EXIT
swiftc -O -default-isolation MainActor IMUNavigator/Shared/Localization.swift IMUNavigator/Views/ArchiveFile.swift IMUNavigator/Views/ArchiveDeleteInteraction.swift Tests/ArchiveDeleteInteractionCheck.swift -o "$binary/archive-check"
python3 -B Tests/ArchiveTwinProof.py "$binary/archive-check"
