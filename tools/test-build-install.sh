#!/bin/zsh
# Проверяет build.sh на временных фикстурах: сборку и подпись во временном
# каталоге, проверку подписи, атомарную замену приложения, сохранение прежних
# сборок и защиту путей. В /Applications ничего не устанавливает.
# Переменные окружения:
#   TMPDIR — каталог для фикстур, по умолчанию системный временный.
# Код возврата: 0 — все проверки прошли, 1 — есть провал.
set -euo pipefail

ROOT=${0:A:h:h}
BUILD=$ROOT/build.sh
FIXTURES=$(mktemp -d "${TMPDIR:-/tmp}/raydesk-build-tests.XXXXXX")

passed=0
failed=0

ok() { print "ok: $1"; passed=$(( passed + 1 )) }
ko() { print -u2 "FAIL: $1"; failed=$(( failed + 1 )) }

cleanup() {
  if [[ -d "$FIXTURES" && "${FIXTURES:t}" == raydesk-build-tests.* ]]; then
    command rm -r -- "$FIXTURES"
  fi
}
trap cleanup EXIT INT TERM

if [[ ! -x "$BUILD" ]]; then
  print -u2 "Ошибка: не найден исполняемый $BUILD"
  exit 1
fi

for required in APP_BUNDLE_ROOT SCRATCH_PATH BUILD_CMD; do
  if ! grep -q -- "$required" "$BUILD"; then
    print -u2 "Ошибка: build.sh не поддерживает $required; проверки не запускаю, чтобы не затронуть реальную установку."
    exit 1
  fi
done

STUB_BUILD=$FIXTURES/stub-build.sh
cat > "$STUB_BUILD" <<'STUB'
#!/bin/zsh
set -euo pipefail
: "${RAYDESK_SCRATCH:?не задан RAYDESK_SCRATCH}"
mkdir -p "$RAYDESK_SCRATCH/release"
cp /bin/echo "$RAYDESK_SCRATCH/release/RayDesk"
STUB
chmod +x "$STUB_BUILD"

case_id=
case_dir=
install_root=
app=
log=
sdk_dir=
build_cmd=
sign_identity=
coreml_compiler=
app_bundle=
app_bundle_root=

fixture() {
  case_id=$1
  case_dir=$FIXTURES/$1
  install_root=$case_dir/install
  app=$install_root/Hovera.app
  log=$case_dir/build.log
  sdk_dir=$case_dir/viture
  build_cmd=$STUB_BUILD
  sign_identity=-
  coreml_compiler=/usr/bin/true
  app_bundle=$app
  app_bundle_root=$install_root
  mkdir -p "$install_root" "$sdk_dir"
  cp /bin/echo "$sdk_dir/libglasses.dylib"
  cp /bin/echo "$sdk_dir/libcarina_vio.dylib"
}

run_build() {
  env APP_BUNDLE="$app_bundle" \
      APP_BUNDLE_ROOT="$app_bundle_root" \
      SCRATCH_PATH="$case_dir/scratch" \
      BUILD_CMD="$build_cmd" \
      COREML_COMPILER="$coreml_compiler" \
      SIGN_IDENTITY="$sign_identity" \
      VITURE_SDK_DIR="$sdk_dir" \
      zsh "$BUILD" >"$log" 2>&1
}

run_build_failing() {
  if run_build; then
    return 1
  fi
  return 0
}

show_log() {
  print -u2 "--- $log"
  command sed -n '1,40p' "$log" >&2
  print -u2 "---"
}

check() {
  local description=$1
  shift
  if "$@" >/dev/null 2>&1; then
    ok "$case_id: $description"
  else
    ko "$case_id: $description"
  fi
}

exists() { [[ -e "$1" ]]; }
missing() { [[ ! -e "$1" ]]; }
signed() { codesign --verify --strict "$1" >/dev/null 2>&1; }
plist_key() {
  local value
  value=$(plutil -extract "$2" raw "$1" 2>/dev/null) && [[ -n $value ]]
}
log_has() { grep -q -- "$1" "$log"; }
no_staging() {
  [[ -z $(find "$install_root" -maxdepth 1 -name '.raydesk-install.*' -print 2>/dev/null) ]]
}

previous_count() {
  local -a dirs
  dirs=("$install_root"/Hovera.app.previous.*(N/))
  print -r -- ${#dirs}
}
no_previous() { [[ $(previous_count) == 0 ]]; }
previous_count_is() { [[ $(previous_count) == "$1" ]]; }
previous_file_exists() {
  local relative=$1 dir
  for dir in "$install_root"/Hovera.app.previous.*(N/); do
    [[ -e "$dir/$relative" ]] && return 0
  done
  return 1
}

seed_old_app() {
  local identifier=${1:-local.raydesk}
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  cp /bin/echo "$app/Contents/MacOS/RayDesk"
  print -r -- "старая сборка" > "$app/Contents/Resources/seed.txt"
  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$identifier</string>
  <key>CFBundleExecutable</key><string>RayDesk</string>
  <key>CFBundlePackageType</key><string>APPL</string>
</dict>
</plist>
PLIST
}

if zsh -n "$BUILD"; then
  ok "syntax: build.sh разбирается zsh"
else
  ko "syntax: build.sh не разбирается zsh"
fi

if grep -q 'rm -rf' "$BUILD"; then
  ko "remove: build.sh не должен содержать rm -rf"
else
  ok "remove: build.sh обходится без rm -rf"
fi

fixture install-fresh
if run_build; then
  check "приложение установлено" exists "$app"
  check "исполняемый файл на месте" exists "$app/Contents/MacOS/Hovera"
  check "исполняемый файл запускаемый" test -x "$app/Contents/MacOS/Hovera"
  check "имя приложения" test "$(plutil -extract CFBundleName raw "$app/Contents/Info.plist")" = Hovera
  check "отображаемое имя приложения" test "$(plutil -extract CFBundleDisplayName raw "$app/Contents/Info.plist")" = Hovera
  check "имя исполняемого файла" test "$(plutil -extract CFBundleExecutable raw "$app/Contents/Info.plist")" = Hovera
  check "сохранён идентификатор настроек" test "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = local.raydesk
  check "подпись приложения проверена" signed "$app"
  check "подпись libglasses проверена" signed "$app/Contents/Frameworks/libglasses.dylib"
  check "подпись libcarina_vio проверена" signed "$app/Contents/Frameworks/libcarina_vio.dylib"
  check "в Info.plist есть отпечаток исходников" plist_key "$app/Contents/Info.plist" RayDeskBuildID
  check "русские тексты разрешений на месте" exists "$app/Contents/Resources/ru.lproj/InfoPlist.strings"
  check "прежних сборок ещё нет" no_previous
  check "временный каталог установки убран" no_staging
else
  ko "install-fresh: build.sh завершился ошибкой"
  show_log
fi

fixture preview
app="$install_root/Hovera Preview.app"
app_bundle=$app
if HOVERA_PREVIEW=1 run_build; then
  check "отдельное имя Preview" test "$(plutil -extract CFBundleDisplayName raw "$app/Contents/Info.plist")" = "Hovera Preview"
  check "отдельный идентификатор Preview" test "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = local.raydesk.preview
  check "подпись Preview проверена" signed "$app"
else
  ko "preview: не удалось собрать Preview"
  show_log
fi

fixture preview-keeps-stable
seed_old_app
if HOVERA_PREVIEW=1 run_build_failing; then
  check "Preview не заменяет основную сборку" exists "$app/Contents/Resources/seed.txt"
  check "сборка не запускалась" missing "$case_dir/scratch"
else
  ko "preview: удалось заменить основную сборку"
fi

fixture upgrade-keeps-old
seed_old_app
if run_build; then
  check "новая сборка установлена" missing "$app/Contents/Resources/seed.txt"
  check "прежняя сборка сохранена" previous_file_exists "Contents/Resources/seed.txt"
  check "прежняя сборка ровно одна" previous_count_is 1
  check "подпись новой сборки проверена" signed "$app"
  check "временный каталог установки убран" no_staging
else
  ko "upgrade-keeps-old: build.sh завершился ошибкой"
  show_log
fi

fixture previous-preserved
seed_old_app
mkdir -p "$install_root/Hovera.app.previous.keep"
print -r -- "чужая сборка" > "$install_root/Hovera.app.previous.keep/marker.txt"
if run_build; then
  check "чужой каталог прежних сборок сохранён" exists "$install_root/Hovera.app.previous.keep/marker.txt"
  check "добавлена ровно одна прежняя сборка" previous_count_is 2
  check "новая сборка установлена" signed "$app"
else
  ko "previous-preserved: build.sh завершился ошибкой"
  show_log
fi

fixture foreign-app-keeps
seed_old_app com.apple.Safari
if run_build_failing; then
  check "чужое приложение не заменено" exists "$app/Contents/Resources/seed.txt"
  check "причина названа" log_has "не принадлежит Hovera"
  check "сборка не запускалась" missing "$case_dir/scratch"
  check "прежняя сборка не создана" no_previous
else
  ko "foreign-app-keeps: чужое приложение не отклонено"
  show_log
fi

fixture build-failure-keeps-old
seed_old_app
build_cmd=/usr/bin/false
if run_build_failing; then
  check "старое приложение не тронуто" exists "$app/Contents/Resources/seed.txt"
  check "прежняя сборка не создана" no_previous
  check "временный каталог установки убран" no_staging
else
  ko "build-failure-keeps-old: build.sh не сообщил об ошибке сборки"
  show_log
fi

fixture model-failure-keeps-old
seed_old_app
coreml_compiler=/usr/bin/false
if run_build_failing; then
  check "старое приложение не тронуто" exists "$app/Contents/Resources/seed.txt"
  check "прежняя сборка не создана" no_previous
  check "временный каталог установки убран" no_staging
else
  ko "model-failure-keeps-old: build.sh не сообщил об ошибке компиляции модели"
  show_log
fi

fixture sign-failure-keeps-old
seed_old_app
sign_identity=no-such-identity
if run_build_failing; then
  check "старое приложение не тронуто" exists "$app/Contents/Resources/seed.txt"
  check "прежняя сборка не создана" no_previous
  check "временный каталог установки убран" no_staging
else
  ko "sign-failure-keeps-old: build.sh не сообщил об ошибке подписи"
  show_log
fi

fixture guard-outside-root
app_bundle=$case_dir/outside/Hovera.app
if run_build_failing; then
  check "путь вне разрешённого корня отклонён" log_has "вне разрешённого корня"
  check "сборка не запускалась" missing "$case_dir/scratch"
  check "каталог вне корня не создан" missing "$case_dir/outside"
else
  ko "guard-outside-root: путь вне корня не отклонён"
  show_log
fi

fixture guard-relative
app_bundle=Hovera.app
if run_build_failing; then
  check "относительный путь отклонён" log_has "абсолютным"
else
  ko "guard-relative: относительный путь не отклонён"
  show_log
fi

fixture guard-suffix
app_bundle=$install_root/Hovera
if run_build_failing; then
  check "путь без .app отклонён" log_has ".app"
else
  ko "guard-suffix: путь без .app не отклонён"
  show_log
fi

fixture guard-symlink
mkdir -p "$case_dir/target-app"
ln -s "$case_dir/target-app" "$app"
if run_build_failing; then
  check "символическая ссылка отклонена" log_has "ссылк"
  check "цель ссылки не тронута" missing "$case_dir/target-app/Contents"
else
  ko "guard-symlink: символическая ссылка не отклонена"
  show_log
fi

fixture viture-missing
seed_old_app
sdk_dir=$case_dir/viture-empty
mkdir -p "$sdk_dir"
if run_build_failing; then
  check "отсутствие библиотек SDK замечено" log_has "VITURE SDK"
  check "старое приложение не тронуто" exists "$app/Contents/Resources/seed.txt"
  check "сборка не запускалась" missing "$case_dir/scratch"
  check "прежняя сборка не создана" no_previous
else
  ko "viture-missing: отсутствие библиотек SDK не замечено"
  show_log
fi

fixture concurrent-install
parallel_build() {
  local case_dir="$case_dir/$1" log="$case_dir/$1.log"
  mkdir -p "$case_dir"
  run_build
}
parallel_build first &
first_pid=$!
parallel_build second &
second_pid=$!
parallel_build third &
third_pid=$!
for pid in $first_pid $second_pid $third_pid; do
  if ! wait "$pid"; then ko "concurrent-install: ошибка установки"; fi
done
check "созданы две независимые резервные копии" previous_count_is 2
check "подпись установленного приложения действительна" signed "$app"
check "нет вложенных приложений" missing "$app/Hovera.app"
for saved in "$install_root"/Hovera.app.previous.*(N/); do
  check "подпись резервной копии действительна" signed "$saved"
done

fixture interrupted-swap
seed_old_app
mkdir -p "$case_dir/bin"
export REAL_PYTHON=$(command -v python3)
cat > "$case_dir/bin/python3" <<'STUB'
#!/bin/zsh
"$REAL_PYTHON" "$@" || exit 1
if [[ $# == 3 && "$1" == "-" ]]; then exit 143; fi
STUB
chmod +x "$case_dir/bin/python3"
if PATH="$case_dir/bin:$PATH" run_build_failing; then
  check "после обмена осталась прежняя сборка" previous_file_exists "Contents/Resources/seed.txt"
  check "новая сборка установлена до сбоя" signed "$app"
  check "очистка безопасна после обмена" no_staging
else
  ko "interrupted-swap: не воспроизведён сбой после обмена"
fi

fixture repeat-install
if run_build; then
  print -r -- "первая установка" > "$app/Contents/Resources/run1.txt"
  if run_build; then
    check "вторая установка прошла" exists "$app"
    check "прежняя сборка получила первую установку" previous_file_exists "Contents/Resources/run1.txt"
    check "прежняя сборка ровно одна" previous_count_is 1
    check "новая сборка чистая" missing "$app/Contents/Resources/run1.txt"
    check "подпись после второй установки проверена" signed "$app"
    check "временный каталог установки убран" no_staging
    if run_build; then
      check "прежние сборки не удаляются" previous_count_is 2
      check "первая установка осталась в истории" previous_file_exists "Contents/Resources/run1.txt"
      check "новая сборка чистая после третьей установки" missing "$app/Contents/Resources/run1.txt"
      check "подпись после третьей установки проверена" signed "$app"
    else
      ko "repeat-install: третья установка завершилась ошибкой"
      show_log
    fi
  else
    ko "repeat-install: вторая установка завершилась ошибкой"
    show_log
  fi
else
  ko "repeat-install: первая установка завершилась ошибкой"
  show_log
fi

print
if (( failed == 0 )); then
  print "Все проверки прошли: $passed"
  exit 0
fi
print -u2 "Провалено проверок: $failed из $(( passed + failed ))"
exit 1
