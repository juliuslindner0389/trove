#!/bin/zsh
# Publishes a new version that installed copies find by themselves: ./release.sh 0.2 "What is new"
# Needs gh, xcodegen, python3, and the certificate named in Config/Release.local (one line, ignored by Git).
set -euo pipefail
cd "${0:h}"
VERSION=${1:?version, such as 0.2}; NOTES=${2:?what is new}
[[ $VERSION =~ '^[0-9]+(\.[0-9]+){1,2}$' ]] || { echo "Not a version: $VERSION"; exit 1; }
SIGN=$(<Config/Release.local)
REPOSITORY=$(sed -n 's/^TROVE_REPOSITORY = *//p' Config/Signing.xcconfig)
[[ $REPOSITORY == */* ]] || { echo "TROVE_REPOSITORY is missing in Config/Signing.xcconfig"; exit 1; }
OUT=build/release; APP=$OUT/Build/Products/Release/Trove.app; mkdir -p build
[[ -z $(git tag -l "v$VERSION") ]] || { echo "v$VERSION exists already"; exit 1; }

sed -i '' -E "s/(CFBundleShortVersionString: )\".*\"/\1\"$VERSION\"/" project.yml
xcodegen generate -q
xcodebuild -project Trove.xcodeproj -scheme Trove -configuration Release -derivedDataPath $OUT -destination 'generic/platform=macOS' \
  ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO build > $OUT.log 2>&1 \
  || { grep -E "error:" $OUT.log; exit 1; }
# Not left to Xcode, which only takes certificates from Apple.
codesign --force --options runtime --timestamp=none --sign "$SIGN" "$APP"
codesign --verify --strict --deep "$APP"

# Nothing personal may leave this Mac: not in the source, not in the app, not in its signature.
# Only the address of the repository may contain a name.
git add -A
found() { LC_ALL=C sed "s|$REPOSITORY||g" | LC_ALL=C grep -aiF -- "$1" | cut -c1-160 }
WORDS=("$USER" "$HOME" "$(id -F)" "$(git config --global user.email || true)"); [[ -f Config/Private.local ]] && WORDS+=("${(@f)$(cat Config/Private.local)}")
for WORD in $WORDS; do
  [[ ${#WORD} -ge 4 ]] || continue
  if git grep --cached -Iin -F -- "$WORD" | found "$WORD"; then echo "Personal: in the source. Nothing was published."; exit 1; fi
  if find "$APP" -type f -exec cat {} + | found "$WORD" | strings; then echo "Personal: in the app. Nothing was published."; exit 1; fi
  if codesign -dvvv "$APP" 2>&1 | grep -v ^Executable= | found "$WORD"; then echo "Personal: in the signature. Nothing was published."; exit 1; fi
done

# The zip is for Trove's own updates, the disk image for people.
rm -f $OUT/Trove.{zip,dmg}; ditto -c -k --keepParent "$APP" $OUT/Trove.zip
TOOLS=build/tools; [[ -x $TOOLS/bin/dmgbuild ]] || { python3 -m venv $TOOLS; $TOOLS/bin/pip install -q --disable-pip-version-check dmgbuild==2.0.0; }
$TOOLS/bin/dmgbuild -s Design/disk-image.py -D app="$APP" -D background=Design/disk-image.tiff Trove $OUT/Trove.dmg > $OUT.log 2>&1 || { tail -5 $OUT.log; exit 1; }
codesign --timestamp=none --sign "$SIGN" $OUT/Trove.dmg
git diff --cached --quiet || git commit -qm "Trove $VERSION"$'\n\n'"$NOTES"
git tag "v$VERSION"
git push -q origin HEAD "v$VERSION"
gh release create "v$VERSION" $OUT/Trove.dmg $OUT/Trove.zip --title "Trove $VERSION" --notes "$NOTES"
