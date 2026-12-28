#!/usr/bin/env bash
# «Доска» (AgentBoard): сервер одной командой. На чистом сервере Ubuntu 24.04 или Debian 12, от root:
#
#   curl -fsSL https://raw.githubusercontent.com/ArtDmSav/agentboard-updates/main/install.sh | bash
#
# С флагами — через «bash -s --», например свой домен и агент:
#
#   curl -fsSL https://raw.githubusercontent.com/ArtDmSav/agentboard-updates/main/install.sh \
#     | bash -s -- --domain board.example.com --with-agent
#
# Флаги — `agentboard-install.py install --help` (docs/SERVER_TASK.md, раздел 37); --dry-run показывает план и ничего
# не меняет. Повторный запуск безопасен: делается только недостающее, а в конце — новый код сопряжения.
#
# Что делает этот файл (загрузчик), и только это:
#   1. проверяет, что это root и Ubuntu 24.04 / Debian 12;
#   2. ставит python3, python3-venv, curl и сертификаты, если их нет (apt);
#   3. скачивает последний выпуск из канала ArtDmSav/agentboard-updates (GitHub Releases) и проверяет его, как
#      обновлятор: подписи Ed25519 channel.json и manifest.json — ключами владельца, вписанными ниже
#      (check_signature, RELEASE_KEYS), выпуск — не старше пола MIN_VERSION, SHA-256 manifest.json — по каналу,
#      размер и SHA-256 архива — по манифесту. Нет подписи, она не по форме, чужой ключ, подпись не сходится или
#      выпуск старше пола — ничего не запускается;
#   4. только тогда берёт из архива установщик этого же выпуска (updater/installer/agentboard-install.py) и запускает
#      `agentboard-install.py install --from-dir <скачанный выпуск> <ваши флаги>`: он проверяет выпуск ещё раз
#      сам (те же подписи) и ставит всё остальное.
# Сам код установки живёт в выпуске, а не здесь: этот файл меняется с форматом канала, ключами выпусков и полом
# выпусков (MIN_VERSION). Доверие — к ключам ниже (их отпечатки — в README канала), а не к хосту загрузки: изменённые
# архив, манифест или канал проверку подписи не пройдут. Старый канал, подписанный по-настоящему (откат), подпись
# пройдёт — его останавливает пол MIN_VERSION: выпуск старше него этот файл не ставит.
#
# Источник — updater/installer/install.sh репозитория «Доски»; в корень канала (ветка main) его кладёт владелец
# (README канала, «Установка»; docs/SERVER_TASK.md, 37.12) — после каждого опубликованного выпуска (его коммит поднял
# MIN_VERSION) и при каждой смене ключей выпусков (до первого выпуска, подписанного новым ключом). Весь файл — одна
# функция, вызванная в последней строке: оборванная загрузка ничего не запустит.
set -euo pipefail

main() {
  local base="https://github.com/ArtDmSav/agentboard-updates" channel="" from_dir="" dry_run=0
  local -a pass=() global=()
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --releases) base="${2:?--releases: нужен адрес}"; global+=(--releases "$2"); shift 2 ;;
      --channel) channel="${2:?--channel: нужен адрес}"; global+=(--channel "$2"); shift 2 ;;
      --from-dir) from_dir="${2:?--from-dir: нужна папка}"; shift 2 ;;
      --dry-run) dry_run=1; pass+=("$1"); shift ;;
      -h|--help) usage; return 0 ;;
      *) pass+=("$1"); shift ;;
    esac
  done
  base="${base%/}"
  [ -n "$channel" ] || channel="$base/releases/latest/download/channel.json"

  say "«Доска»: установка сервера одной командой$([ "$dry_run" = 1 ] && echo ' — пробный запуск, ничего не меняется')"
  if [ "$(id -u)" != 0 ] && [ "$dry_run" != 1 ]; then
    die "запустите от root: sudo -i, затем команду ещё раз (или … | sudo bash)"
  fi
  [ -r "$OS_RELEASE" ] || die "нет $OS_RELEASE: не понять, что это за система"
  local os_id os_version os_name
  os_id="$(os_field ID)"
  os_version="$(os_field VERSION_ID)"
  os_name="$(os_field PRETTY_NAME)"
  os_name="${os_name:-$os_id $os_version}"
  case "$os_id:$os_version" in
    ubuntu:24.04|debian:12) say "  система: $os_name" ;;
    *) die "система «$os_name» не поддерживается: нужна Ubuntu 24.04 или Debian 12 (лучше — чистый сервер)" ;;
  esac
  case "$(uname -m)" in
    x86_64|aarch64) ;;
    *) say "  ! процессор $(uname -m): проверено только на x86_64 и aarch64" ;;
  esac

  local -a need=()
  command -v python3 >/dev/null 2>&1 || need+=(python3)
  python3 -c 'import ensurepip, venv' >/dev/null 2>&1 || need+=(python3-venv)
  command -v curl >/dev/null 2>&1 || need+=(curl)
  [ -e /etc/ssl/certs/ca-certificates.crt ] || need+=(ca-certificates)
  if [ "${#need[@]}" -gt 0 ]; then
    if [ "$dry_run" = 1 ]; then
      say "  будет поставлено: ${need[*]} (apt-get install)"
      if ! command -v python3 >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1; then
        die "без python3 и curl пробный запуск дальше не пройти: запустите без --dry-run" \
          "(или apt-get install -y python3 curl)"
      fi
    else
      say "  ставлю: ${need[*]}"
      export DEBIAN_FRONTEND=noninteractive
      apt-get update -q >/dev/null || die "apt-get update не прошёл: нет сети или зеркала apt недоступны"
      apt-get install -y -q --no-install-recommends "${need[@]}" >/dev/null \
        || die "apt-get install ${need[*]} не прошёл"
    fi
  fi
  python3 -c 'import sys; sys.exit(sys.version_info < (3, 11))' \
    || die "Python $(python3 -V 2>&1) — нужен 3.11 или новее"

  local work release
  # The folder is removed when the script ends, whatever the way: the trap runs after main has returned, so it names
  # the folder itself, not the local variable.
  work="$(mktemp -d /tmp/agentboard-install.XXXXXX)"
  # shellcheck disable=SC2064  # expanded now, on purpose
  trap "rm -rf -- '$work'" EXIT
  release="$work/release"
  mkdir -m 0700 "$release"
  if [ -n "$from_dir" ]; then
    [ -d "$from_dir" ] || die "--from-dir $from_dir: нет такой папки"
    local file
    for file in "$from_dir"/channel.json "$from_dir"/manifest.json "$from_dir"/*.sig \
                "$from_dir"/agentboard-server-*.tar.gz; do
      if [ -f "$file" ] && [ ! -L "$file" ]; then cp "$file" "$release/"; fi
    done
    [ -f "$release/channel.json" ] && [ -f "$release/manifest.json" ] \
      || die "в $from_dir нет channel.json и manifest.json"
    say "  выпуск — из папки $from_dir"
  else
    say "  канал выпусков: $channel"
    fetch "$channel" "$release/channel.json" 65536 || die "не скачать $channel — нет связи с GitHub?"
    fetch "$channel.sig" "$release/channel.json.sig" 1024 \
      || die "не скачать подпись канала $channel.sig: без проверенной подписи ничего не ставлю"
  fi

  # Подпись канала — до того, как из него что-то берётся.
  local signed_by="" channel_key
  check_signature channel "$release/channel.json"
  channel_key="$signed_by"

  # Канал → тег и SHA-256 манифеста последнего выпуска; не старше пола MIN_VERSION (защита от отката).
  local facts tag version manifest_sha facts_code=0
  facts="$(python3 -I - "$release/channel.json" <<'PY'
import json, re, sys

MIN_VERSION = "1.70.0"
# The oldest server release this install.sh installs: a channel validly signed but old (a rollback by whoever can
# write the channel's releases, or an old channel.json handed over with --channel / --from-dir) is refused. It is the
# newest release: scripts/ci-config-check.sh (item 30) keeps it the newest of server/release/, so a release commit
# raises it, and the owner puts this file into the channel once that release is published (docs/SERVER_TASK.md
# 37.12).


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
)" || facts_code=$?
  case "$facts_code" in
    0) ;;
    4) die "канал отдаёт выпуск ${facts%% *}, а этот install.sh ставит выпуски не старше ${facts##* }: это откат на" \
         "старый выпуск — ничего не ставлю. Скачайте install.sh заново (README канала, «Установка»)" ;;
    *) die "channel.json не по форме: это не канал выпусков «Доски»" ;;
  esac
  read -r tag version manifest_sha <<<"$facts"
  if [ -z "$from_dir" ]; then
    fetch "$base/releases/download/$tag/manifest.json" "$release/manifest.json" 65536 \
      || die "не скачать manifest.json выпуска $version"
    fetch "$base/releases/download/$tag/manifest.json.sig" "$release/manifest.json.sig" 1024 \
      || die "не скачать подпись manifest.json выпуска $version: без проверенной подписи ничего не ставлю"
  fi
  [ "$(sha256 "$release/manifest.json")" = "$manifest_sha" ] \
    || die "SHA-256 manifest.json выпуска $version не совпал с каналом: ничего не ставлю"
  check_signature manifest "$release/manifest.json"

  # Манифест → архив: имя, адрес, размер, SHA-256.
  local name url size artifact_sha
  facts="$(python3 -I - "$release/manifest.json" "$version" <<'PY'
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
)" || die "manifest.json выпуска $version не по форме"
  read -r name url size artifact_sha <<<"$facts"
  if [ -z "$from_dir" ]; then
    say "  выпуск $version: скачиваю $name"
    fetch "$url" "$release/$name" "$size" || die "не скачать $url"
  fi
  [ -f "$release/$name" ] || die "нет архива $name"
  [ "$(wc -c <"$release/$name" | tr -d ' ')" = "$size" ] || die "размер $name не совпал с манифестом: ничего не ставлю"
  [ "$(sha256 "$release/$name")" = "$artifact_sha" ] || die "SHA-256 $name не совпал с манифестом: ничего не ставлю"
  if [ "$channel_key" = "$signed_by" ]; then
    say "  выпуск $version проверен: подписи канала и манифеста — ключ $signed_by, SHA-256 манифеста и архива сходятся"
  else
    say "  выпуск $version проверен: подпись канала — ключ $channel_key, манифеста — $signed_by;" \
      "SHA-256 манифеста и архива сходятся"
  fi

  local installer="agentboard-server-$version/updater/installer/agentboard-install.py"
  tar -xzf "$release/$name" -C "$work" "$installer" 2>/dev/null \
    || die "в выпуске $version нет установщика ($installer)"
  python3 -I "$work/$installer" install --help >/dev/null 2>&1 \
    || die "установщик выпуска $version не умеет установку одной командой: нужен выпуск 1.19.0 или новее"

  local code=0
  if (exec </dev/tty) 2>/dev/null; then
    python3 -I "$work/$installer" "${global[@]}" install --from-dir "$release" "${pass[@]}" </dev/tty || code=$?
  else
    python3 -I "$work/$installer" "${global[@]}" install --from-dir "$release" "${pass[@]}" </dev/null || code=$?
  fi
  return "$code"
}

usage() {
  printf '%s\n' \
    "«Доска»: установка сервера одной командой (Ubuntu 24.04 / Debian 12, от root)." \
    "  curl -fsSL https://raw.githubusercontent.com/ArtDmSav/agentboard-updates/main/install.sh | bash" \
    "  … | bash -s -- --domain board.example.com    свой домен (иначе — <IP>.sslip.io)" \
    "  … | bash -s -- --with-agent                   ещё Claude Code и сессии «Агентов»" \
    "  … | bash -s -- --dry-run                      только показать план" \
    "Остальные флаги — у установщика выпуска (agentboard-install.py install --help); docs/SERVER_TASK.md, раздел 37."
}

say() { printf '%s\n' "$*"; }

die() {
  printf '\nошибка: %s\n' "$*" >&2
  exit 1
}

sha256() { sha256sum "$1" | cut -d' ' -f1; }

# check_signature KIND FILE: the Ed25519 signature FILE.sig of FILE (channel.json or manifest.json; design C.5 of
# docs/SERVER_UPDATES_DESIGN.md: the domain AB-RELEASE-<KIND>-1, the envelope {format, alg, key_id, sig}) by a key of
# RELEASE_KEYS below — the updater's list (updater/agentboard_updater/release_keys.json; scripts/ci-config-check.sh,
# item 30, keeps them the same), its keys of role `primary` or `backup` (never `test`), as the updater and the
# installer trust them. Sets
# `signed_by` to "<key_id> (<role>)"; anything else — no .sig, a malformed one, an unknown key, a signature that does
# not hold, a broken list — stops the install with the reason. The check is the installer's own (RFC 8032 in pure
# Python, byte for byte its code; updater/tests/test_bootstrap.py runs it on the vectors' signature cases): python3 is
# all it needs, and the keys cannot come from the command line or the environment.
check_signature() {
  local kind="$1" file="$2" name out code=0
  name="$(basename "$file")"
  if [ ! -f "$file.sig" ] || [ -L "$file.sig" ]; then
    die "нет подписи $name ($name.sig): выпуск без подписи владельца не ставлю"
  fi
  out="$(python3 -I - "$kind" "$file" "$file.sig" <<'VERIFY'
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
)" || code=$?
  local reason="${out%% *}" key="${out#* }"
  case "$code:$reason" in
    0:*) signed_by="$reason ($key)"; return 0 ;;
    3:bad_envelope) die "подпись $name не по форме ($name.sig): ничего не ставлю" ;;
    3:unknown_key)
      die "$name подписан ключом $key, которого нет в этом install.sh: ничего не ставлю. Если владелец сменил" \
        "ключ выпусков — скачайте install.sh заново (отпечатки ключей — в README канала)" ;;
    3:bad_signature) die "подпись $name не сходится (ключ $key): файл подменён или повреждён — ничего не ставлю" ;;
    3:keys) die "в этом install.sh нет годного списка ключей выпусков: скачайте его заново" ;;
    *) die "подпись $name не проверить (python3, код $code): ничего не ставлю" ;;
  esac
}

# os_field NAME: a field of /etc/os-release (sourced in a subshell, as the file is meant to be read).
os_field() {
  # shellcheck disable=SC1090  # the server's own file
  (. "$OS_RELEASE" && eval "printf '%s' \"\${$1:-}\"")
}

# Tests put another system's file here (updater/tests/test_bootstrap.py); on a server it is always /etc/os-release.
OS_RELEASE="${AGENTBOARD_OS_RELEASE:-/etc/os-release}"

# fetch URL FILE MAX_BYTES: только HTTPS, повторы, не больше MAX_BYTES.
fetch() {
  curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL --retry 3 --retry-delay 2 --connect-timeout 20 \
    --max-filesize "$3" -o "$2" "$1"
}

main "$@"
