# The macOS 27 SDK needs macro plugins that only come with full Xcode, so build against 26 when it's there.
S=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk; [ -d "$S" ] && export SDKROOT="$S"
