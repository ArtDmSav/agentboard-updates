#!/usr/bin/env bash
# «Доска» (AgentBoard): помощник на Mac одной командой. Он выполняет на этом Mac команды агента, которым владелец их
# разрешил, каждую — в песочнице macOS (docs/BOARD_CONTRACT.md, 8.160). Команду с адресом и кодом показывает
# приложение: «Настройки» → «Устройства» → «Подключить Mac».
#
#   curl -qfsSL https://raw.githubusercontent.com/ArtDmSav/agentboard-updates/main/mac.sh | bash -s -- <адрес> <код>
#   … | bash                    обновить: подключение, папки и устройства остаются
#   … | bash -s -- uninstall    убрать помощника с этого Mac
#
# Нужен Mac с процессором Apple, macOS 15 или новее и инструменты командной строки Apple (xcode-select --install).
# Права администратора не нужны: от root этот файл не работает.
#
# Что он делает:
#   1. скачивает последний выпуск из канала ArtDmSav/agentboard-updates (GitHub Releases) и проверяет его так же, как
#      install.sh сервера: подписи Ed25519 channel.json и manifest.json — ключами владельца, вписанными ниже
#      (RELEASE_KEYS), выпуск — не старше пола MIN_VERSION, SHA-256 manifest.json — по каналу, размер и SHA-256
#      архива — по манифесту. Что-то не сошлось — ничего не собирается и не запускается;
#   2. берёт из архива только папку mac/ и собирает из неё программу здесь же (swift build);
#   3. кладёт её в ~/Applications/AgentBoard Mac.app, пишет ~/Library/LaunchAgents/com.artdmsav.agentboard.mac.plist,
#      подключает Mac к серверу по коду и запускает: дальше помощник запускается сам при входе.
#
# Источник — mac/install/mac.sh репозитория «Доски»; в корень канала (ветка main) его кладёт владелец, вместе с
# install.sh, — и при каждой смене ключей выпусков. Весь файл — одна функция, вызванная в последней строке:
# оборванная загрузка ничего не запустит. Оболочка macOS — bash 3.2: длинные вставки поэтому стоят вне «$(…)».
set -euo pipefail

main() {
  local mode="" host="" code=""
  case "$#:${1:-}" in
    0:) mode=update ;;
    1:-h|1:--help) usage; return 0 ;;
    1:uninstall) mode=uninstall ;;
    2:*) mode=pair; host="$1"; code="$2" ;;
    *) usage >&2; return 2 ;;
  esac
  if [ "$mode" = pair ]; then
    is_host "$host" || die "адрес сервера не по форме: скопируйте команду из приложения целиком"
    is_code "$code" || die "код не по форме: скопируйте команду из приложения целиком"
  fi

  PATH="$TOOLS"
  export PATH
  [ "$(uname -s)" = Darwin ] || die "это не Mac"
  [ "$(id -u)" != 0 ] || die "запустите без sudo, от своего имени"
  case "${HOME:-}" in
    /?*) [ -d "$HOME" ] || die "нет домашней папки $HOME" ;;
    *) die "не понять, где домашняя папка" ;;
  esac
  if [ "$mode" = uninstall ]; then
    uninstall
    return 0
  fi
  check_mac
  if [ "$mode" = update ] && ! is_connected; then
    die "помощник на этом Mac ещё не подключён. В приложении: «Настройки» → «Устройства» → «Подключить Mac» —" \
      "и вставьте сюда команду оттуда"
  fi

  # The folder is removed when the script ends, whatever the way: the trap runs after main has returned, so the name is
  # not a local one.
  # It stands in the helper's own folder, which is closed to the commands of the agent: in a common temporary folder one of
  # them could change the program between its building and its signing.
  local own="$HOME/Library/AgentBoardMac"
  mkdir -p "$own"
  chmod 0700 "$own"
  rm -rf -- "${HOME:?}/Library/AgentBoardMac/build"
  mkdir -m 0700 "$own/build"
  WORK="$(mktemp -d "$own/build/agentboard-mac.XXXXXX")"
  trap clean EXIT
  local version=""
  download "$WORK"
  build "$WORK" "$version"
  stop_helper
  put_in_place "$WORK/$NAME.app"
  local program="$HOME/Applications/$NAME.app/Contents/MacOS/agentboard-mac"
  mkdir -p "$HOME/Library/LaunchAgents"
  agent_plist "$HOME/Library/LaunchAgents/$LABEL.plist" "$LABEL" "$program"

  local paired=0
  if [ "$mode" = pair ]; then
    "$program" pair "$host" "$code" </dev/null || paired=$?
  fi
  # A new code that did not work leaves the former connection as it was.
  if is_connected; then start_helper; fi
  [ "$paired" = 0 ] || die "программа установлена, но Mac не подключён: возьмите в приложении новую команду и" \
    "вставьте её сюда"
  if [ "$mode" = pair ]; then
    say "Готово. Значок помощника — в строке меню вверху экрана. Выберите папку, потом подключите «Доску»:" \
      "на этом Mac — кнопкой, на iPhone — QR-кодом."
  else
    say "Готово: помощник обновлён, подключение и папки прежние."
  fi
}

usage() {
  printf '%s\n' \
    "«Доска»: помощник на Mac (процессор Apple, macOS 15 или новее)." \
    "  … | bash -s -- <адрес> <код>   поставить и подключить: команду целиком даёт приложение," \
    "                                 «Настройки» → «Устройства» → «Подключить Mac»" \
    "  … | bash                       обновить" \
    "  … | bash -s -- uninstall       убрать"
}

say() { printf '%s\n' "$*"; }

die() {
  printf '\nошибка: %s\n' "$*" >&2
  exit 1
}

NAME="AgentBoard Mac"
LABEL="com.artdmsav.agentboard.mac"
RELEASES="https://github.com/ArtDmSav/agentboard-updates"
WORK=""
# Only the system's own programs. Tests put theirs here (updater/tests/test_mac_install.py).
TOOLS="${AGENTBOARD_MAC_TOOLS:-/usr/bin:/bin:/usr/sbin:/sbin}"

is_connected() { [ -f "$HOME/Library/AgentBoardMac/state.json" ]; }

clean() {
  case "$WORK" in
    /*/AgentBoardMac/build/agentboard-mac.??????) rm -rf -- "${WORK%/*}" ;;
  esac
}

# A plain address, with a port or without, and nothing a shell or a URL could take for more.
is_host() {
  local LC_ALL=C label='[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?'
  local whole="^$label([.]$label)+(:[0-9]{1,5})?\$"
  [ "${#1}" -le 259 ] && [[ "$1" =~ $whole ]]
}

is_code() {
  local LC_ALL=C whole='^[A-Za-z2-9]{4}-?[A-Za-z2-9]{4}$'
  [[ "$1" =~ $whole ]]
}

check_mac() {
  if [ "$(uname -m)" != arm64 ]; then
    if [ "$(sysctl -n hw.optional.arm64 2>/dev/null || true)" = 1 ]; then
      die "«Терминал» запущен через Rosetta. В Finder: «Программы» → «Утилиты» → «Терминал» → «Свойства» — снимите" \
        "«Открывать с помощью Rosetta», откройте его заново и повторите команду"
    fi
    die "нужен Mac с процессором Apple (M1 или новее)"
  fi
  local system swift
  system="$(sw_vers -productVersion)"
  case "${system%%.*}" in
    ''|*[!0-9]*) die "не понять версию macOS: $system" ;;
  esac
  [ "${system%%.*}" -ge 15 ] || die "нужна macOS 15 или новее, а здесь $system"
  # Asked first: without them the very name «swift» opens a window of the system.
  xcode-select -p >/dev/null 2>&1 \
    || die "нужны инструменты командной строки Apple. Запустите: xcode-select --install — дождитесь конца установки и" \
      "повторите команду"
  swift="$(swift --version 2>/dev/null </dev/null | sed -n 's/.*Swift version \([0-9][0-9]*\)[.].*/\1/p')" || swift=""
  case "$swift" in
    ''|*[!0-9]*) die "swift не запускается. Если стоит Xcode, откройте его один раз и примите условия; если нет —" \
      "запустите: xcode-select --install. Потом повторите команду" ;;
  esac
  [ "$swift" -ge 6 ] || die "инструменты командной строки Apple старые (Swift $swift, нужен 6): «Системные настройки» →" \
    "«Основные» → «Обновление ПО», потом повторите команду"
}

# download WORK: the last release, checked as install.sh of the server does; its mac/ is put into WORK/source, and
# `version` is set.
download() {
  local work="$1" release="$1/release" channel="$RELEASES/releases/latest/download/channel.json"
  mkdir -m 0700 "$release"
  say "«Доска»: скачиваю последний выпуск"
  fetch "$channel" "$release/channel.json" 65536 || die "не скачать $channel — нет связи с GitHub?"
  fetch "$channel.sig" "$release/channel.json.sig" 1024 \
    || die "не скачать подпись канала $channel.sig: без проверенной подписи ничего не ставлю"
  # The signature of the channel comes before anything is taken from it.
  check_signature channel "$release/channel.json"

  local facts="$work/facts" facts_code=0 one="" two="" three="" four=""
  channel_facts "$release/channel.json" >"$facts" || facts_code=$?
  read -r one two three <"$facts" || true
  case "$facts_code" in
    0) ;;
    4) die "канал отдаёт выпуск $one, а этот mac.sh ставит выпуски не старше $two: это откат на старый выпуск —" \
         "ничего не ставлю. Возьмите команду в приложении ещё раз" ;;
    *) die "channel.json не по форме: это не канал выпусков «Доски»" ;;
  esac
  local tag="$one" manifest_sha="$three"
  version="$two"
  fetch "$RELEASES/releases/download/$tag/manifest.json" "$release/manifest.json" 65536 \
    || die "не скачать manifest.json выпуска $version"
  fetch "$RELEASES/releases/download/$tag/manifest.json.sig" "$release/manifest.json.sig" 1024 \
    || die "не скачать подпись manifest.json выпуска $version: без проверенной подписи ничего не ставлю"
  [ "$(sha256 "$release/manifest.json")" = "$manifest_sha" ] \
    || die "SHA-256 manifest.json выпуска $version не совпал с каналом: ничего не ставлю"
  check_signature manifest "$release/manifest.json"

  manifest_facts "$release/manifest.json" "$version" >"$facts" || die "manifest.json выпуска $version не по форме"
  read -r one two three four <"$facts" || true
  local name="$one" url="$two" size="$three" artifact_sha="$four"
  fetch "$url" "$release/$name" "$size" || die "не скачать $url"
  [ "$(wc -c <"$release/$name" | tr -d ' ')" = "$size" ] || die "размер $name не совпал с манифестом: ничего не ставлю"
  [ "$(sha256 "$release/$name")" = "$artifact_sha" ] || die "SHA-256 $name не совпал с манифестом: ничего не ставлю"
  say "  выпуск $version проверен: подписи и SHA-256 сходятся"

  tar -xzf "$release/$name" -C "$work" "agentboard-server-$version/mac" 2>/dev/null \
    || die "в выпуске $version нет помощника для Mac"
  mv "$work/agentboard-server-$version/mac" "$work/source"
  [ -f "$work/source/Package.swift" ] || die "в выпуске $version нет помощника для Mac"
}

# build WORK VERSION: the program from WORK/source, as WORK/AgentBoard Mac.app.
build() {
  local work="$1" version="$2" bin own contents="$1/$NAME.app/Contents"
  say "  собираю программу, это несколько минут"
  if ! swift build -c release --product agentboard-mac --package-path "$work/source" --scratch-path "$work/build" \
      </dev/null >"$work/build.log" 2>&1; then
    tail -n 25 "$work/build.log" >&2
    die "программа не собралась (выпуск $version). Обновите инструменты командной строки Apple («Системные настройки» →" \
      "«Основные» → «Обновление ПО») и повторите команду"
  fi
  bin="$(swift build -c release --show-bin-path --package-path "$work/source" --scratch-path "$work/build" \
    </dev/null 2>/dev/null)/agentboard-mac"
  own="$("$bin" version </dev/null 2>/dev/null)" || own=""
  [[ "$own" =~ ^[0-9]{1,4}[.][0-9]{1,4}[.][0-9]{1,4}$ ]] || die "собранная программа не запускается"
  mkdir -p "$contents/MacOS"
  cp "$bin" "$contents/MacOS/agentboard-mac"
  chmod 0755 "$contents/MacOS/agentboard-mac"
  app_info "$contents/Info.plist" "$LABEL" "$NAME" "$own"
  if ! codesign --force --sign - --identifier "$LABEL" "$work/$NAME.app" >"$work/codesign.log" 2>&1 \
      || ! codesign --verify --strict "$work/$NAME.app" >>"$work/codesign.log" 2>&1; then
    cat "$work/codesign.log" >&2
    die "программу не подписать (codesign)"
  fi
  say "  помощник $own собран"
}

# The program ends its commands first: that takes seconds, and never more than twenty.
stop_helper() {
  local id left=50
  id="$(id -u)"
  launchctl bootout "gui/$id/$LABEL" >/dev/null 2>&1 || true
  # One started by hand.
  pkill -U "$id" -x agentboard-mac >/dev/null 2>&1 || true
  while pgrep -U "$id" -x agentboard-mac >/dev/null 2>&1; do
    left=$((left - 1))
    [ "$left" -gt 0 ] || die "помощник не закрывается. Закройте его сами: значок в строке меню → «Выйти», — и" \
      "повторите команду"
    sleep 0.5
  done
}

# put_in_place NEW: the former program is taken away only when the new one stands in its place.
put_in_place() {
  local app="$HOME/Applications/$NAME.app"
  mkdir -p "$HOME/Applications"
  remove_beside
  # From another disk this is a copy: it is made beside the place first.
  mv "$1" "$app.new"
  if [ -e "$app" ]; then mv "$app" "$app.old"; fi
  if ! mv "$app.new" "$app"; then
    if [ -e "$app.old" ]; then mv "$app.old" "$app"; fi
    die "программу не положить в $app"
  fi
  remove_beside
}

# Everything this file ever removes from the home stands here and in `uninstall`, by its whole name.
remove_beside() {
  rm -rf -- "${HOME:?}/Applications/AgentBoard Mac.app.new" "${HOME:?}/Applications/AgentBoard Mac.app.old"
}

# The browser of the agent goes with the helper; the window «Войти на сайты…» stays when the helper was killed, and it
# would write its profile anew behind the back of `uninstall`. Known by the folder of that profile: no other Chrome is
# touched.
stop_browser() {
  local id left=20 profile="user-data-dir=$HOME/Library/AgentBoardMac/Chrome"
  id="$(id -u)"
  # The home may have signs that mean something in a pattern.
  profile="$(printf '%s' "$profile" | sed 's/[][\\.*^$+?(){}|]/\\&/g')"
  pkill -U "$id" -f "$profile" >/dev/null 2>&1 || true
  while pgrep -U "$id" -f "$profile" >/dev/null 2>&1; do
    left=$((left - 1))
    if [ "$left" -le 0 ]; then
      pkill -KILL -U "$id" -f "$profile" >/dev/null 2>&1 || true
      return 0
    fi
    sleep 0.5
  done
}

uninstall() {
  say "«Доска»: убираю помощника с этого Mac"
  stop_helper
  stop_browser
  rm -f -- "${HOME:?}/Library/LaunchAgents/com.artdmsav.agentboard.mac.plist"
  if [ -d "$HOME/Library/AgentBoardMac" ]; then
    # Packages may have left folders nobody may write to.
    chmod -R u+rwX "$HOME/Library/AgentBoardMac" 2>/dev/null || true
    rm -rf -- "${HOME:?}/Library/AgentBoardMac"
  fi
  remove_beside
  rm -rf -- "${HOME:?}/Applications/AgentBoard Mac.app"
  say "Готово. Журнал команд остался: ~/Library/Logs/$NAME — его можно удалить."
  say "Уберите этот Mac и в приложении: «Настройки» → «Устройства»."
}

start_helper() {
  local domain left=10
  domain="gui/$(id -u)"
  launchctl enable "$domain/$LABEL" >/dev/null 2>&1 || true
  # The former one may still be on its way out of launchd.
  until launchctl bootstrap "$domain" "$HOME/Library/LaunchAgents/$LABEL.plist" >/dev/null 2>&1; do
    left=$((left - 1))
    if [ "$left" -le 0 ]; then
      say "  ! сейчас помощник не запустился: он запустится сам при следующем входе в систему"
      return 0
    fi
    sleep 0.5
  done
}

sha256() { shasum -a 256 "$1" | cut -d' ' -f1; }

# fetch URL FILE MAX_BYTES: только HTTPS, повторы, не больше MAX_BYTES. Первым — -q: настройки из ~/.curlrc не читаются.
fetch() {
  curl -q --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL --retry 3 --retry-delay 2 --connect-timeout 20 \
    --max-filesize "$3" -o "$2" "$1"
}

# channel_facts CHANNEL: the tag, the version and the SHA-256 of the manifest of the last release; 4 — a rollback.
channel_facts() {
  python3 -I - "$1" <<'PY'
import json, re, sys

MIN_VERSION = "1.70.0"
# The first release that has the helper. A channel validly signed but older is a rollback by whoever can write the
# channel's releases, and has nothing to build.


def key(version):
    return tuple(int(part) for part in version.split("."))


try:
    ch = json.load(open(sys.argv[1], encoding="utf-8"))
    row = ch["releases"][0]
    assert ch["latest"] == row["version"]
    assert re.fullmatch(r"[0-9]{1,4}\.[0-9]{1,4}\.[0-9]{1,4}", row["version"])
    assert re.fullmatch(r"server-v" + re.escape(row["version"]) + r"(-rc[0-9]{1,3})?", row["tag"])
    assert re.fullmatch(r"[0-9a-f]{64}", row["manifest_sha256"])
except Exception:
    sys.exit(1)
if key(row["version"]) < key(MIN_VERSION):
    print(row["version"], MIN_VERSION)
    sys.exit(4)
print(row["tag"], row["version"], row["manifest_sha256"])
PY
}

# manifest_facts MANIFEST VERSION: the archive's name, address, size and SHA-256.
manifest_facts() {
  python3 -I - "$1" "$2" <<'PY'
import json, re, sys
try:
    m = json.load(open(sys.argv[1], encoding="utf-8"))
    a = m["artifact"]
    assert m["product"] == "agentboard-server" and m["version"] == sys.argv[2]
    assert a["name"] == f"agentboard-server-{sys.argv[2]}.tar.gz"
    assert re.fullmatch(r"https://[A-Za-z0-9./_-]+", a["url"]) and a["url"].endswith("/" + a["name"])
    assert type(a["size"]) is int and 0 < a["size"] <= 100_000_000
    assert re.fullmatch(r"[0-9a-f]{64}", a["sha256"])
except Exception:
    sys.exit(1)
print(a["name"], a["url"], a["size"], a["sha256"])
PY
}

# app_info FILE LABEL NAME VERSION: Info.plist. The texts are what macOS shows when a command first looks into a folder
# the system guards — one the owner has given to the agent.
app_info() {
  python3 -I - "$@" <<'PY'
import plistlib, sys
path, label, name, version = sys.argv[1:]
why = "Команды агента выполняются в папке, которую вы выбрали для него."
info = {"CFBundleIdentifier": label, "CFBundleName": name, "CFBundleDisplayName": name,
        "CFBundleExecutable": "agentboard-mac", "CFBundlePackageType": "APPL", "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleShortVersionString": version, "CFBundleVersion": version, "CFBundleDevelopmentRegion": "ru",
        "LSMinimumSystemVersion": "15.0", "LSUIElement": True, "LSAppNapIsDisabled": True,
        "NSHighResolutionCapable": True, "NSDocumentsFolderUsageDescription": why,
        "NSDesktopFolderUsageDescription": why, "NSDownloadsFolderUsageDescription": why,
        "NSRemovableVolumesUsageDescription": why, "NSNetworkVolumesUsageDescription": why}
with open(path, "wb") as fh:
    plistlib.dump(info, fh)
PY
}

# agent_plist FILE LABEL PROGRAM: started at login, and again after a crash, but not after «Выйти».
agent_plist() {
  python3 -I - "$@" <<'PY'
import os, plistlib, sys
path, label, program = sys.argv[1:]
agent = {"Label": label, "ProgramArguments": [program, "run"], "RunAtLoad": True, "KeepAlive": {"SuccessfulExit": False},
         "LimitLoadToSessionType": "Aqua", "ProcessType": "Interactive", "AssociatedBundleIdentifiers": label,
         "StandardOutPath": "/dev/null", "StandardErrorPath": "/dev/null"}
with open(os.open(path + ".new", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o644), "wb") as fh:
    plistlib.dump(agent, fh)
os.replace(path + ".new", path)
PY
}

# check_signature KIND FILE: the Ed25519 signature FILE.sig of FILE (channel.json or manifest.json), the very check of
# updater/installer/install.sh with its keys (updater/tests/test_mac_install.py and scripts/ci-config-check.sh, item 30,
# keep them the same). Anything but a signature of the owner's stops with the reason.
check_signature() {
  local kind="$1" file="$2" name code=0 reason="" key=""
  name="$(basename "$file")"
  if [ ! -f "$file.sig" ] || [ -L "$file.sig" ]; then
    die "нет подписи $name ($name.sig): выпуск без подписи владельца не ставлю"
  fi
  verify "$kind" "$file" "$file.sig" >"$file.checked" || code=$?
  read -r reason key <"$file.checked" || true
  case "$code:$reason" in
    0:?*) return 0 ;;
    3:bad_envelope) die "подпись $name не по форме ($name.sig): ничего не ставлю" ;;
    3:unknown_key)
      die "$name подписан ключом $key, которого нет в этом mac.sh: ничего не ставлю. Если владелец сменил ключ" \
        "выпусков — возьмите команду в приложении ещё раз (отпечатки ключей — в README канала)" ;;
    3:bad_signature) die "подпись $name не сходится (ключ $key): файл подменён или повреждён — ничего не ставлю" ;;
    3:keys) die "в этом mac.sh нет годного списка ключей выпусков: скачайте его заново" ;;
    *) die "подпись $name не проверить (python3, код $code): ничего не ставлю" ;;
  esac
}

verify() {
  python3 -I - "$@" <<'VERIFY'
from __future__ import annotations

import base64
import binascii
import hashlib
import json
import re
import sys

RELEASE_KEYS = """{"format": 1, "signatures": "on",
 "keys": [{"key_id": "0dc349ef1c7751b9", "public": "zdGAm91CiHLTFnvRA27HVEQ9LM7RQI0sI94kGLM/l1w=", "role": "primary"},
          {"key_id": "88b25c0283ce53e2", "public": "ItETEAsqcW34w72EyPeI23ZAHmnv46HxMfexrGWhkiU=", "role": "backup"}]}
"""
DOMAINS = {"manifest": b"AB-RELEASE-MANIFEST-1\n", "channel": b"AB-RELEASE-CHANNEL-1\n"}
SIG_MAX = 1024


# RFC 8032, section 6 (the reference implementation, verification only) — agentboard-install.py's, byte for byte.
_P = 2 ** 255 - 19
_Q = 2 ** 252 + 27742317777372353535851937790883648493
_D = -121665 * pow(121666, _P - 2, _P) % _P
_SQRT_M1 = pow(2, (_P - 1) // 4, _P)


def _add(a: tuple[int, int, int, int], b: tuple[int, int, int, int]) -> tuple[int, int, int, int]:
    x1, y1, z1, t1 = a
    x2, y2, z2, t2 = b
    aa, bb = (y1 - x1) * (y2 - x2) % _P, (y1 + x1) * (y2 + x2) % _P
    cc, dd = t1 * 2 * _D * t2 % _P, z1 * 2 * z2 % _P
    e, f, g, h = bb - aa, dd - cc, dd + cc, bb + aa
    return e * f % _P, g * h % _P, f * g % _P, e * h % _P


def _mul(s: int, p: tuple[int, int, int, int]) -> tuple[int, int, int, int]:
    q = (0, 1, 1, 0)
    while s > 0:
        if s & 1:
            q = _add(q, p)
        p = _add(p, p)
        s >>= 1
    return q


def _equal(a: tuple[int, int, int, int], b: tuple[int, int, int, int]) -> bool:
    return (a[0] * b[2] - b[0] * a[2]) % _P == 0 and (a[1] * b[2] - b[1] * a[2]) % _P == 0


def _recover_x(y: int, sign: int) -> int | None:
    if y >= _P:
        return None
    x2 = (y * y - 1) * pow(_D * y * y + 1, _P - 2, _P) % _P
    if x2 == 0:
        return None if sign else 0
    x = pow(x2, (_P + 3) // 8, _P)
    if (x * x - x2) % _P != 0:
        x = x * _SQRT_M1 % _P
    if (x * x - x2) % _P != 0:
        return None
    if (x & 1) != sign:
        x = _P - x
    return x


_GY = 4 * pow(5, _P - 2, _P) % _P
_GX = _recover_x(_GY, 0) or 0
_G = (_GX, _GY, 1, _GX * _GY % _P)


def _decompress(s: bytes) -> tuple[int, int, int, int] | None:
    if len(s) != 32:
        return None
    y = int.from_bytes(s, "little")
    sign = y >> 255
    y &= (1 << 255) - 1
    x = _recover_x(y, sign)
    return None if x is None else (x, y, 1, x * y % _P)


def ed25519_verify(public: bytes, message: bytes, signature: bytes) -> bool:
    if len(public) != 32 or len(signature) != 64:
        return False
    a = _decompress(public)
    r = _decompress(signature[:32])
    if a is None or r is None:
        return False
    s = int.from_bytes(signature[32:], "little")
    if s >= _Q:
        return False
    h = int.from_bytes(hashlib.sha512(signature[:32] + public + message).digest(), "little") % _Q
    return _equal(_mul(s, _G), _add(r, _mul(h, a)))


def refuse(reason: str, detail: str = "") -> None:
    print(f"{reason} {detail}".strip())
    sys.exit(3)


def b64(value: object) -> bytes | None:
    if not isinstance(value, str) or not value.isascii():
        return None
    try:
        return base64.b64decode(value, validate=True)
    except (binascii.Error, ValueError):
        return None


def unique(pairs: list[tuple[str, object]]) -> dict[str, object]:
    out: dict[str, object] = {}
    for key, value in pairs:
        if key in out:
            raise ValueError(f"duplicate key {key!r}")
        out[key] = value
    return out


def constant(name: str) -> object:
    raise ValueError(f"{name} is not JSON")


def trusted() -> dict[str, tuple[bytes, str]]:
    """key_id → (public, role): every key of RELEASE_KEYS but role test; signatures must be on."""
    keys: dict[str, tuple[bytes, str]] = {}
    try:
        doc = json.loads(RELEASE_KEYS)
        if doc.get("format") != 1 or doc.get("signatures", "on") != "on":
            raise ValueError("signatures")
        for entry in doc["keys"]:
            public = b64(entry["public"])
            if public is None or len(public) != 32 or hashlib.sha256(public).hexdigest()[:16] != entry["key_id"]:
                raise ValueError("key_id")
            if entry["role"] in ("primary", "backup"):
                keys[entry["key_id"]] = (public, entry["role"])
    except (ValueError, KeyError, TypeError):
        refuse("keys")
    if not keys:
        refuse("keys")
    return keys


kind, path, sig_path = sys.argv[1:4]
keys = trusted()
with open(path, "rb") as fh:
    data = fh.read()
with open(sig_path, "rb") as fh:
    sig = fh.read(SIG_MAX + 1)
try:
    env = json.loads(sig.decode("utf-8"), parse_constant=constant, object_pairs_hook=unique) \
        if len(sig) <= SIG_MAX else None
except (UnicodeDecodeError, ValueError, RecursionError):
    env = None
if not isinstance(env, dict) or set(env) != {"format", "alg", "key_id", "sig"} or type(env["format"]) is not int \
        or env["format"] != 1 or env["alg"] != "ed25519" or not isinstance(env["key_id"], str) \
        or not re.fullmatch(r"[0-9a-f]{16}", env["key_id"]):
    refuse("bad_envelope")
raw = b64(env["sig"])
if raw is None or len(raw) != 64:
    refuse("bad_envelope")
key = keys.get(env["key_id"])
if key is None:
    refuse("unknown_key", env["key_id"])
if not ed25519_verify(key[0], DOMAINS[kind] + data, raw):
    refuse("bad_signature", env["key_id"])
print(env["key_id"], key[1])
VERIFY
}

main "$@"
