#!/bin/zsh
# Собирает Hovera.app и устанавливает её в APP_BUNDLE.
# Упаковка, подпись и проверка подписи идут во временном каталоге рядом с целью.
# Существующее приложение заменяется атомарным обменом renamex_np(RENAME_SWAP),
# прежняя сборка получает рядом имя <APP_BUNDLE>.previous.<время> и сохраняется.
# Переменные окружения:
#   HOVERA_PREVIEW — значение 1 собирает Hovera Preview.app с отдельным идентификатором.
#   APP_BUNDLE — путь установки, по умолчанию /Applications/Hovera.app.
#   APP_BUNDLE_ROOT — если задан, установка разрешена только внутри него.
#   SIGN_IDENTITY — идентичность codesign; по умолчанию первая «Apple Development»,
#     чтобы разрешение на запись экрана не сбрасывалось после каждой пересборки.
#   SCRATCH_PATH — каталог артефактов swift build, по умолчанию .build.
#   VITURE_SDK_DIR — каталог библиотек SDK; по умолчанию Vendor/viture/aarch64
#     текущей или основной рабочей копии Git.
#   BUILD_CMD — команда сборки вместо swift build; получает RAYDESK_SCRATCH.
#   COREML_COMPILER — компилятор Core ML, по умолчанию «xcrun coremlcompiler».
set -euo pipefail
cd "$(dirname "$0")"
ROOT=$PWD
BUNDLE_ID=local.raydesk

fail() { print -u2 "Ошибка: $*"; exit 1 }

APP_NAME=Hovera
case ${HOVERA_PREVIEW:-0} in
  0) ;;
  1) APP_NAME="Hovera Preview"; BUNDLE_ID=local.raydesk.preview ;;
  *) fail "HOVERA_PREVIEW должен быть 0 или 1" ;;
esac
APP=${APP_BUNDLE:-/Applications/$APP_NAME.app}
if [[ "$BUNDLE_ID" == local.raydesk.preview && "${APP:A}" == /Applications/Hovera.app ]]; then
  fail "Preview нельзя установить вместо основной Hovera"
fi
SCRATCH=${SCRATCH_PATH:-.build}
COREML_COMPILER=${COREML_COMPILER:-xcrun coremlcompiler}
BUILD_CMD=${BUILD_CMD:-}

remove_temp_tree() {
  local target=$1 parent=$2 pattern=$3
  [[ -e "$target" ]] || return 0
  [[ -d "$target" && ! -L "$target" ]] || return 1
  [[ "${target:h}" == "$parent" ]] || return 1
  [[ "${target:t}" == ${~pattern} ]] || return 1
  command rm -r -- "$target"
}

verify_app() {
  local target=$1
  codesign --verify --strict "$target" || return 1
  local library
  for library in "$target"/Contents/Frameworks/*.dylib(N); do
    codesign --verify --strict "$library" || return 1
  done
}

[[ "$APP" == /* ]] || fail "APP_BUNDLE должен быть абсолютным путём: $APP"
[[ "$APP" == *.app ]] || fail "APP_BUNDLE должен оканчиваться на .app: $APP"
[[ "$APP" != *"/../"* && "$APP" != */.. ]] || fail "APP_BUNDLE не должен содержать ..: $APP"
case "$APP" in
  /|/Applications|/Applications/) fail "APP_BUNDLE указывает на системный каталог: $APP" ;;
  /System/*|/usr/*|/bin/*|/sbin/*|/etc/*) fail "APP_BUNDLE в защищённом каталоге: $APP" ;;
esac
[[ ! -L "$APP" ]] || fail "APP_BUNDLE — символическая ссылка: $APP"
[[ ! -e "$APP" || -d "$APP" ]] || fail "APP_BUNDLE существует и не является каталогом: $APP"

APP_DIR=${APP:h}

if [[ -n "${APP_BUNDLE_ROOT:-}" ]]; then
  ALLOWED_ROOT=${APP_BUNDLE_ROOT:A}
  RESOLVED_APP=${APP:A}
  [[ "$RESOLVED_APP" == "$ALLOWED_ROOT"/* ]] || fail "APP_BUNDLE вне разрешённого корня $ALLOWED_ROOT: $APP"
fi

mkdir -p "$APP_DIR"
[[ -w "$APP_DIR" ]] || fail "каталог установки недоступен для записи: $APP_DIR"

if [[ -e "$APP" ]]; then
  EXISTING_BUNDLE_ID=$(plutil -extract CFBundleIdentifier raw "$APP/Contents/Info.plist" 2>/dev/null || true)
  [[ "$EXISTING_BUNDLE_ID" == "$BUNDLE_ID" ]] || fail "существующее приложение не принадлежит Hovera ($EXISTING_BUNDLE_ID): $APP"
fi

SDK_DIR=${VITURE_SDK_DIR:-Vendor/viture/aarch64}
if [[ -z "${VITURE_SDK_DIR:-}" && ! -d "$SDK_DIR" ]]; then
  COMMON_GIT_DIR=$(git rev-parse --path-format=absolute --git-common-dir)
  SDK_DIR="$(dirname "$COMMON_GIT_DIR")/Vendor/viture/aarch64"
fi
WITH_VITURE=0
if [[ -n "${VITURE_SDK_DIR:-}" || -d "$SDK_DIR" ]]; then
  for SDK_LIBRARY in libglasses.dylib libcarina_vio.dylib; do
    [[ -f "$SDK_DIR/$SDK_LIBRARY" ]] || fail "не найден VITURE SDK: $SDK_DIR/$SDK_LIBRARY"
  done
  WITH_VITURE=1
else
  print -u2 "VITURE SDK не найден: приложение будет собрано только для RayNeo. Задайте VITURE_SDK_DIR для поддержки VITURE."
fi

IDENTITY=${SIGN_IDENTITY:-$(security find-identity -p codesigning -v | awk -F'"' '/Apple Development/ {print $2; exit}')}
IDENTITY=${IDENTITY:--}

STAGE_ROOT=

cleanup() {
  if [[ -n "$STAGE_ROOT" ]]; then
    remove_temp_tree "$STAGE_ROOT" "$APP_DIR" '.raydesk-install.*' || true
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir -p "$SCRATCH"
if [[ -n "$BUILD_CMD" ]]; then
  export RAYDESK_SCRATCH="$SCRATCH"
  ${=BUILD_CMD}
else
  swift build -c release --scratch-path "$SCRATCH"
fi
BINARY="$SCRATCH/release/RayDesk"
[[ -f "$BINARY" ]] || fail "сборка не создала $BINARY"

STAGE_ROOT=$(mktemp -d "$APP_DIR/.raydesk-install.XXXXXX") || fail "не удалось создать временный каталог в $APP_DIR"
STAGED_APP="$STAGE_ROOT/${APP:t}"
mkdir -p "$STAGED_APP/Contents/MacOS" "$STAGED_APP/Contents/Resources"
install -m 0755 "$BINARY" "$STAGED_APP/Contents/MacOS/Hovera"

${=COREML_COMPILER} compile "$ROOT/Sources/RayDesk/Models/FaceLandmarks.mlpackage" "$STAGED_APP/Contents/Resources" >/dev/null

cat > "$STAGED_APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleExecutable</key><string>Hovera</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleShortVersionString</key><string>0.4.3</string>
  <key>CFBundleVersion</key><string>15</string>
  <key>LSEnvironment</key>
  <dict>
    <key>HOVERA_VITURE_IMU_PREDICTION</key><string>1</string>
    <key>HOVERA_RAYNEO_IMU_PREDICTION</key><string>1</string>
  </dict>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>NSScreenCaptureUsageDescription</key><string>$APP_NAME shows a virtual monitor in the glasses.</string>
  <key>NSCameraUsageDescription</key><string>$APP_NAME tells from the camera where your head is, so the screens stay in place. Frames are not saved.</string>
</dict>
</plist>
PLIST

# Тексты разрешений система берёт из своей локализации, а не из выбранного в приложении языка.
mkdir -p "$STAGED_APP/Contents/Resources/en.lproj" "$STAGED_APP/Contents/Resources/ru.lproj"
cat > "$STAGED_APP/Contents/Resources/en.lproj/InfoPlist.strings" <<STRINGS
"NSScreenCaptureUsageDescription" = "$APP_NAME shows a virtual monitor in the glasses.";
"NSCameraUsageDescription" = "$APP_NAME tells from the camera where your head is, so the screens stay in place. Frames are not saved.";
STRINGS
cat > "$STAGED_APP/Contents/Resources/ru.lproj/InfoPlist.strings" <<STRINGS
"NSScreenCaptureUsageDescription" = "$APP_NAME показывает виртуальный монитор в очках.";
"NSCameraUsageDescription" = "$APP_NAME оценивает по камере, где голова, чтобы экраны держались на месте. Кадры не сохраняются.";
STRINGS

# Отпечаток исходников включает незакоммиченные изменения, а не только commit.
APP_BUNDLE="$STAGED_APP" python3 - <<'BUILDINFO'
import datetime, hashlib, os, pathlib, plistlib, subprocess
root = pathlib.Path.cwd()
h = hashlib.sha256()
for path in sorted([*(p for p in root.glob('Sources/**/*') if p.is_file() and p.suffix in {'.swift', '.c', '.h', '.txt'}), root / 'Package.swift', root / 'build.sh']):
    h.update(str(path.relative_to(root)).encode())
    h.update(path.read_bytes())
path = pathlib.Path(os.environ['APP_BUNDLE']) / 'Contents/Info.plist'
with path.open('rb') as file:
    info = plistlib.load(file)
info.update(RayDeskBuildID=h.hexdigest()[:12],
            RayDeskCommit=subprocess.check_output(['git', 'rev-parse', '--short', 'HEAD'], text=True).strip(),
            RayDeskSource=str(root), RayDeskBuildTime=datetime.datetime.now(datetime.timezone.utc).isoformat())
with path.open('wb') as file:
    plistlib.dump(info, file)
BUILDINFO

# Официальный SDK VITURE кладём рядом с исполняемым файлом: libglasses ищет
# libcarina_vio через @loader_path и грузится из Frameworks, если он там есть.
if [[ $WITH_VITURE == 1 ]]; then
  mkdir -p "$STAGED_APP/Contents/Frameworks"
  cp "$SDK_DIR/libglasses.dylib" "$SDK_DIR/libcarina_vio.dylib" "$STAGED_APP/Contents/Frameworks/"
  codesign --force --sign "$IDENTITY" "$STAGED_APP/Contents/Frameworks/libcarina_vio.dylib" "$STAGED_APP/Contents/Frameworks/libglasses.dylib"
fi

codesign --force --sign "$IDENTITY" "$STAGED_APP"
verify_app "$STAGED_APP" || fail "подпись собранного приложения не проверяется: $STAGED_APP"

python3 - "$STAGED_APP" "$APP" <<'INSTALL'
import ctypes, datetime, itertools, os, pathlib, plistlib, sys

RENAME_SWAP = 2
RENAME_EXCL = 4
rename = ctypes.CDLL(None, use_errno=True).renamex_np
rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
rename.restype = ctypes.c_int

def move(source, target, flags):
    if rename(os.fsencode(source), os.fsencode(target), flags) != 0:
        code = ctypes.get_errno()
        raise OSError(code, os.strerror(code), str(target))

def identifier(app):
    with (app / "Contents/Info.plist").open("rb") as stream:
        return plistlib.load(stream)["CFBundleIdentifier"]

staged, app = map(pathlib.Path, sys.argv[1:])
try:
    move(staged, app, RENAME_EXCL)
except FileExistsError:
    if app.is_symlink() or identifier(app) != identifier(staged):
        sys.exit(f"Нельзя заменить чужое приложение: {app}")
    stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    for index in itertools.count():
        suffix = f"-{index}" if index else ""
        previous = app.with_name(f"{app.name}.previous.{stamp}{suffix}")
        try:
            move(staged, previous, RENAME_EXCL)
            break
        except FileExistsError:
            continue
    move(previous, app, RENAME_SWAP)
    print(f"Прежняя сборка: {previous}")
print(f"Готово: {app}")
INSTALL
