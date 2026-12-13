# Shedcraft

An offline music practice player for Apple Silicon, macOS 15+. Apache-2.0.

With Xcode 16+ selected, run from the repository root.

```sh
swift test
xcodebuild -project Shedcraft.xcodeproj -scheme ShedApp -derivedDataPath .build/Xcode CODE_SIGNING_ALLOWED=NO build
open .build/Xcode/Build/Products/Debug/Shedcraft.app
```

The checked-in project consumes local SwiftPM targets. After changing project.yml
or adding app files regenerate with XcodeGen 2.49 (`xcodegen generate`).
