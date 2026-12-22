#!/usr/bin/env bash
# Builds the DevTools extension web app and copies it into
# packages/grpc_devtools_logger/extension/devtools/build, then validates it.
# Run this after every change to packages/grpc_devtools_logger_extension.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
EXT="$ROOT/packages/grpc_devtools_logger_extension"
PKG="$ROOT/packages/grpc_devtools_logger"

cd "$EXT"
flutter pub get
dart run devtools_extensions build_and_copy --source=. --dest="$PKG/extension/devtools"
dart run devtools_extensions validate --package="$PKG"

echo
echo "Done. Commit packages/grpc_devtools_logger/extension/devtools/build/"
echo "so it is included when the package is published to pub.dev."
