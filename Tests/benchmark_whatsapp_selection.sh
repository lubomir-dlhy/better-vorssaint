#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Vorssaint
# Run from the repository root with a pre-batching revision as the argument.
set -euo pipefail
base=${1:?pass the baseline git revision}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
dir=Sources/Vorssaint/Services/ManagedDownloads
sed -n '/^enum WhatsAppDownloadCategory:/,/^}/p' "$dir/WhatsAppDownloadSupport.swift" > "$tmp/Category.swift"
sed '/^enum TestHarnessTests/,$d' Tests/TestSuite.swift > "$tmp/TestSuite.swift"
for version in baseline working; do
    if [[ $version == baseline ]]; then
        git show "$base:$dir/WhatsAppDownloadManager.swift" > "$tmp/source"
    else
        cp "$dir/WhatsAppDownloadManager.swift" "$tmp/source"
    fi
    {
        echo 'import Foundation
import Combine
final class WhatsAppDownloadManager: ObservableObject {'
        sed -n '/^    struct Candidate:/,/^    }/p; /^    @Published var candidates:/p; /^    func selectRules()/,/^    func exclude(/ { /func exclude(/!p; }' "$tmp/source"
        echo '}'
    } > "$tmp/Manager.swift"
    cat > "$tmp/main.swift" <<'SWIFT'
import Foundation
import Combine

let working = CommandLine.arguments[1] == "working"
for count in working ? [3000, 100000] : [3000] {
    let input = WhatsAppSelectionTests.candidates(count)
    let manager = WhatsAppDownloadManager()
    var events = 0
    let token = manager.objectWillChange.sink { events += 1 }
    withExtendedLifetime(token) {
        for automatic in [false, true] {
            let select = automatic ? manager.selectAutomaticRules : manager.selectRules
            var times = [Double]()
            for _ in 0..<8 {
                manager.candidates = input
                events = 0
                let start = DispatchTime.now().uptimeNanoseconds
                select()
                times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
                precondition(manager.candidates.count == count)
                for (i, row) in manager.candidates.enumerated() {
                    var expected = input[i]
                    expected.include = !expected.excluded && (automatic ? expected.eligibleForAutomaticCleanup : expected.eligibleForRules)
                    precondition(row == expected)
                }
            }
            print(CommandLine.arguments[1], count, "automatic", automatic,
                  "median ms", times.dropFirst().sorted()[3], "events", events)
        }
    }
}
if working {
    let suite = TestSuite()
    WhatsAppSelectionTests.run(suite)
    suite.finish()
}
SWIFT
    swiftc -O "$tmp"/*.swift Tests/WhatsAppSelectionTests.swift -o "$tmp/bench"
    "$tmp/bench" "$version"
done
