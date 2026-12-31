# Finds a Java 17+ to build with: whatever is set already, then macOS's list, then Android Studio's own.
if [ -z "${JAVA_HOME:-}" ]; then
    JAVA_HOME="$(/usr/libexec/java_home -v 17+ 2>/dev/null || true)"
    [ -n "$JAVA_HOME" ] || JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
fi
[ -x "$JAVA_HOME/bin/java" ] || { echo "Java 17 or newer is needed. Installing Android Studio provides it."; exit 1; }
export JAVA_HOME
