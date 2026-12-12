#!/bin/sh
set -eu

source="$PROJECT_DIR/../build/transcoder/macos/ffmpeg"
destination="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Helpers/ffmpeg"
if [ ! -x "$source" ]; then
  rm -f "$destination"
  exit 0
fi

mkdir -p "$(dirname "$destination")"
install -m 755 "$source" "$destination"
codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" \
  --entitlements "$PROJECT_DIR/Runner/Transcoder.entitlements" "$destination"
