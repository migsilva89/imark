#!/bin/bash
# Builds Imark.app and installs it so Launch Services picks up the file
# associations and the Quick Look extension.
#
#   ./build.sh            build + install to ~/Applications
#   ./build.sh --no-install   build into dist/ only
#   ./build.sh --debug        debug configuration (faster compile)

set -euo pipefail

cd "$(dirname "$0")"
ROOT="$PWD"

CONFIG="release"
INSTALL=1
# A side-by-side build with its own name and bundle id, so work in progress
# never replaces the copy you actually use.
DEV=0
for arg in "$@"; do
	case "$arg" in
		--debug) CONFIG="debug" ;;
		--no-install) INSTALL=0 ;;
		--dev) DEV=1; CONFIG="debug" ;;
		*) echo "unknown option: $arg" >&2; exit 2 ;;
	esac
done

if [ "$DEV" -eq 1 ]; then
	APP_NAME="Imark Dev"
	BUNDLE_ID="pt.miguelsilva.imark.dev"
else
	APP_NAME="Imark"
	BUNDLE_ID="pt.miguelsilva.imark"
fi

APP="$ROOT/dist/$APP_NAME.app"
INSTALL_DIR="${IMARK_INSTALL_DIR:-/Applications}"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

# Ad-hoc is enough for this machine. Set IMARK_SIGN_IDENTITY to a Developer ID
# ("Developer ID Application: Name (TEAMID)") to produce a build that runs on
# someone else's Mac without Gatekeeper complaining.
SIGN_IDENTITY="${IMARK_SIGN_IDENTITY:--}"

step() { printf '\n\033[1;35m▸ %s\033[0m\n' "$1"; }

# ---------------------------------------------------------------- renderer

# Resources/ is generated, so a fresh clone has no bundle at all. Skipping the
# renderer here used to be a warning, which meant a clean checkout could build,
# sign and ship an app that renders nothing, with no sign anything went wrong.
if [ ! -d "$ROOT/renderer/node_modules" ]; then
	echo "error: renderer/node_modules is missing — the app would ship without" >&2
	echo "       its renderer and show a blank window. Run:" >&2
	echo "           cd renderer && npm ci" >&2
	exit 1
fi

step "renderer (esbuild)"
(cd "$ROOT/renderer" && node build.mjs)

# ------------------------------------------------------------------ swift

# A release is one app for both kinds of Mac. Debug and dev builds stay native
# so the edit/build loop is fast, and so they build on an Intel Mac too.
ARCHS=()
if [ "$CONFIG" = "release" ]; then
	ARCHS=(--arch arm64 --arch x86_64)
fi

step "swift build ($CONFIG)"
swift build -c "$CONFIG" ${ARCHS[@]+"${ARCHS[@]}"}
BIN="$(swift build -c "$CONFIG" ${ARCHS[@]+"${ARCHS[@]}"} --show-bin-path)"

# Generated after both builds, from what actually ships: the JavaScript bundle
# and Sparkle's resolved binary framework.
node "$ROOT/Support/licences.mjs"

# --------------------------------------------------------------- assemble

step "assemble $APP_NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" \
         "$APP/Contents/Resources" \
         "$APP/Contents/Frameworks" \
         "$APP/Contents/PlugIns/ImarkQuickLook.appex/Contents/MacOS"

cp "$BIN/Imark" "$APP/Contents/MacOS/Imark"
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
ditto "$BIN/Sparkle.framework" "$SPARKLE"
# Imark itself is not sandboxed. Sparkle's XPC services exist only to cross a
# sandbox boundary, so keeping them would add two executables and two signatures
# that can never be used here.
rm -rf "$SPARKLE/Versions/B/XPCServices" "$SPARKLE/XPCServices"
cp "$ROOT/Support/Imark-Info.plist" "$APP/Contents/Info.plist"
if [ "$DEV" -eq 1 ]; then
	# Renamed and re-identified in place: two bundles with the same id would
	# fight over Launch Services and you would never know which one opened.
	/usr/libexec/PlistBuddy -c "Set :CFBundleName $APP_NAME" \
		-c "Set :CFBundleDisplayName $APP_NAME" \
		-c "Set :CFBundleIdentifier $BUNDLE_ID" \
		"$APP/Contents/Info.plist" >/dev/null
	# Handler rank is left alone: both builds stay "Alternate", so the dev copy
	# shows up in Open With for testing without ever stealing the default.
fi
printf 'APPL????' > "$APP/Contents/PkgInfo"

if [ -d "$ROOT/Resources" ]; then
	cp -R "$ROOT/Resources/." "$APP/Contents/Resources/"
fi
# Interface translations, one Support/Localizations/<code>.json each: an
# .lproj per language and CFBundleLocalizations listing them (Support/localize.mjs).
node "$ROOT/Support/localize.mjs" build "$APP/Contents/Resources" "$APP/Contents/Info.plist"
# The files the window is useless without, checked in the assembled bundle
# rather than in the tree it was copied from. mermaid.js is its own file, loaded
# before bundle.js, and without it no diagram is drawn.
for file in bundle.js mermaid.js; do
	[ -f "$APP/Contents/Resources/$file" ] \
		|| { echo "error: $file is not in the app — the renderer did not build" >&2; exit 1; }
done
if [ -f "$ROOT/Support/AppIcon.icns" ]; then
	cp "$ROOT/Support/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
else
	echo "warning: no icon — run 'swift Support/make-icon.swift'" >&2
fi

# The shell command, beside the resources it drives. Installed by symlink from
# the app rather than copied out, so it can never be a version behind the app it
# opens documents in.
cp "$ROOT/Support/imark" "$APP/Contents/Resources/imark"
chmod +x "$APP/Contents/Resources/imark"

# The agent integration travels inside the app: the script that does the work,
# and the skill and commands that point a coding agent at it. One source — the
# same files the plugin ships — so the two can never drift apart, and the paths
# inside them are rewritten to this bundle when somebody installs them.
mkdir -p "$APP/Contents/Resources/agent/commands"
cp "$ROOT/plugin/scripts/imark.mjs" "$APP/Contents/Resources/agent/imark.mjs"
cp "$ROOT/plugin/skills/imark-comments/SKILL.md" "$APP/Contents/Resources/agent/SKILL.md"
cp "$ROOT"/plugin/commands/*.md "$APP/Contents/Resources/agent/commands/"

# The app rewrites those copies on the first launch of a new version, and it has
# to know which files out there are its own before it overwrites anything. So
# every version it ships gets its hash recorded here, once, and the record
# travels in the bundle. A build that forgot this would ship an app that
# recognises nothing and therefore refreshes nothing.
SHIPPED="$ROOT/Support/shipped-agent-files.txt"
record_shipped() {
	local name="$1" file="$2" hash
	hash="$(shasum -a 256 "$file" | cut -d' ' -f1)"
	grep -qF "$hash  $name" "$SHIPPED" || printf '%s  %s\n' "$hash" "$name" >> "$SHIPPED"
}
record_shipped "SKILL.md" "$ROOT/plugin/skills/imark-comments/SKILL.md"
for command in "$ROOT"/plugin/commands/*.md; do
	record_shipped "commands/$(basename "$command")" "$command"
done
cp "$SHIPPED" "$APP/Contents/Resources/agent/shipped.txt"

# macOS shows Credits.html in the standard About panel on its own, so the
# third-party notices travel with the binary without a line of UI code.
if [ -f "$ROOT/Support/Credits.html" ]; then
	cp "$ROOT/Support/Credits.html" "$APP/Contents/Resources/Credits.html"
fi

APPEX="$APP/Contents/PlugIns/ImarkQuickLook.appex"
cp "$BIN/ImarkQuickLook" "$APPEX/Contents/MacOS/ImarkQuickLook"
cp "$ROOT/Support/QuickLook-Info.plist" "$APPEX/Contents/Info.plist"
if [ "$DEV" -eq 1 ]; then
	/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID.quicklook" \
		-c "Set :CFBundleDisplayName $APP_NAME Quick Look" \
		"$APPEX/Contents/Info.plist" >/dev/null
fi

# The extension is sandboxed and cannot count on reading the containing app's
# Resources, so it gets its own copy of the renderer.
mkdir -p "$APPEX/Contents/Resources"
if [ -d "$ROOT/Resources" ]; then
	cp -R "$ROOT/Resources/." "$APPEX/Contents/Resources/"
	# The Live editor (editor.html/js/css, and editor-diagrams.js, its diagrams)
	# is the app's alone: Quick Look only previews, and has no reason to carry
	# CodeMirror. `editor.*` does not match `editor-diagrams.js`, hence both.
	# mermaid.js stays: the reading page loads it before bundle.js.
	rm -f "$APPEX/Contents/Resources/"editor.* "$APPEX/Contents/Resources/"editor-*
fi
node "$ROOT/Support/localize.mjs" build "$APPEX/Contents/Resources" "$APPEX/Contents/Info.plist"

# Every executable in the bundle, Sparkle's helpers included, checked before it
# is signed: one thin binary is enough for the app to fail on the other Mac.
if [ "$CONFIG" = "release" ]; then
	while IFS= read -r -d '' file; do
		file -b "$file" | grep -q '^Mach-O' || continue
		archs=" $(lipo -archs "$file") "
		case "$archs" in *" arm64 "*) ;; *) archs="" ;; esac
		case "$archs" in *" x86_64 "*) ;; *) archs="" ;; esac
		[ -n "$archs" ] || {
			echo "error: ${file#"$APP"/} is not universal ($(lipo -archs "$file"))" >&2
			exit 1
		}
	done < <(find "$APP" -type f -print0)
fi

# ----------------------------------------------------------------- sign

# Inner bundles must be sealed before the outer one, or the outer signature
# is invalidated the moment the extension changes.
if [ "$SIGN_IDENTITY" = "-" ]; then
	step "sign (ad-hoc)"
	TIMESTAMP="--timestamp=none"
	EXTRA=""
else
	step "sign ($SIGN_IDENTITY)"
	TIMESTAMP="--timestamp"
	EXTRA="--options=runtime"
fi

# shellcheck disable=SC2086
codesign --force --sign "$SIGN_IDENTITY" $TIMESTAMP $EXTRA \
	"$SPARKLE/Versions/B/Autoupdate" >/dev/null 2>&1
# shellcheck disable=SC2086
codesign --force --sign "$SIGN_IDENTITY" $TIMESTAMP $EXTRA \
	"$SPARKLE/Versions/B/Updater.app" >/dev/null 2>&1
# shellcheck disable=SC2086
codesign --force --sign "$SIGN_IDENTITY" $TIMESTAMP $EXTRA "$SPARKLE" >/dev/null 2>&1
# shellcheck disable=SC2086
codesign --force --sign "$SIGN_IDENTITY" $TIMESTAMP $EXTRA \
	--entitlements "$ROOT/Support/QuickLook.entitlements" "$APPEX" >/dev/null 2>&1
# shellcheck disable=SC2086
codesign --force --sign "$SIGN_IDENTITY" $TIMESTAMP $EXTRA "$APP" >/dev/null 2>&1
codesign --verify --deep --strict "$APP" && echo "signature ok"

# --------------------------------------------------------------- install

if [ "$INSTALL" -eq 1 ]; then
	step "install into $INSTALL_DIR"
	mkdir -p "$INSTALL_DIR"
	# A stale copy confuses Launch Services more than a missing one.
	rm -rf "${INSTALL_DIR:?}/$APP_NAME.app"
	cp -R "$APP" "$INSTALL_DIR/$APP_NAME.app"

	step "register with Launch Services"
	"$LSREGISTER" -f "$INSTALL_DIR/$APP_NAME.app"
	echo "registered"
	printf '\n\033[1;32m✓ %s installed at %s\033[0m\n' "$APP_NAME" "$INSTALL_DIR/$APP_NAME.app"
else
	printf '\n\033[1;32m✓ %s\033[0m\n' "$APP"
fi
