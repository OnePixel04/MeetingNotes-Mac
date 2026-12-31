#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p .build/module-cache
sed 's/^@main struct MeetingNotesApp/struct MeetingNotesApp/' Sources/MeetingNotes/MeetingNotesApp.swift > .build/AppForTests.swift
setopt extendedglob
xcrun swiftc -swift-version 5 -module-cache-path .build/module-cache -parse-as-library Sources/MeetingNotes/*.swift~*/MeetingNotesApp.swift .build/AppForTests.swift tests/TimelineTests.swift -o .build/timeline
.build/timeline
