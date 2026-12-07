#!/bin/zsh
# Compiles the standalone Swift logic with swiftc (no Xcode project, no Core ML, no Simulator) and runs the alarm-gate checks.
set -e
cd "${0:A:h}/.."
B=$(mktemp -d)
swiftc -O Sources/*.swift Tests/alarmgate/main.swift -o $B/alarmgate
$B/alarmgate
