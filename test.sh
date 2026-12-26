#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
swiftc -DTESTING -DLOCAL_TEST Sources/{Link,Routing,Input,Cursor,Gestures,Bluetooth,Wake}.swift Tests/main.swift -o .build/test
.build/test
swiftc -DTESTING -DLOCAL_TEST Sources/{Link,Routing,Gestures,Bluetooth}.swift Tests/Rescue/main.swift -o .build/rescue
.build/rescue
swiftc -DTESTING -DLOCAL_TEST Sources/{Link,Routing,Gestures,Bluetooth,Clipboard,FileStream}.swift Tests/Clipboard/main.swift -o .build/test-clipboard
.build/test-clipboard
