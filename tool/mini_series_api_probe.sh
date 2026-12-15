#!/usr/bin/env bash
# Mini-Series v2 episodes + playback preparation: contract, timing and
# side-effect probe against the TEST server only.
#
# Usage (values come from the QA account; nothing is stored or printed):
#   FILMYTELL_TOKEN=... FILMYTELL_USER_ID=... FILMYTELL_DEVICE_ID=... \
#   MINI_SERIES_ID=1 tool/mini_series_api_probe.sh
# Optional: FILMYTELL_API_BASE (default: the test server), CHECK_EXPIRY=1
# (waits 70 s to confirm prepared credentials expire).
#
# It never purchases, never calls /signed-url and never records a view.
set -euo pipefail

BASE="${FILMYTELL_API_BASE:-http://ec2-13-201-27-141.ap-south-1.compute.amazonaws.com:8080/ott/}"
case "$BASE" in
  *filmytell.com*) echo "Refusing to run against production ($BASE)." >&2; exit 2 ;;
esac
: "${FILMYTELL_TOKEN:?set FILMYTELL_TOKEN}" "${FILMYTELL_USER_ID:?set FILMYTELL_USER_ID}"
: "${FILMYTELL_DEVICE_ID:?set FILMYTELL_DEVICE_ID}" "${MINI_SERIES_ID:?set MINI_SERIES_ID}"
PLATFORM="${FILMYTELL_PLATFORM:-ANDROID}"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
AUTH=(-H "Authorization: Bearer $FILMYTELL_TOKEN" -H "Accept: application/json")

call() { # call NAME METHOD PATH [BODY] -> prints "NAME http=… ms=…", body in $WORK/NAME
  local name=$1 method=$2 path=$3 body=${4:-}
  local args=(-sS -m 30 -o "$WORK/$name" -w "%{http_code} %{time_total}\n" -X "$method" "${AUTH[@]}")
  [ -n "$body" ] && args+=(-H "Content-Type: application/json" -H "X-Device-Id: $FILMYTELL_DEVICE_ID" -d "$body")
  read -r code secs < <(curl "${args[@]}" "${BASE}${path}")
  printf '%-28s http=%s ms=%.0f\n' "$name" "$code" "$(echo "$secs*1000" | bc)"
  echo "$code" > "$WORK/$name.code"
}
json() { python3 -c "import json,sys; d=json.load(open('$WORK/$1')); print($2)"; }
prepare_body() {
  printf '{"contentId":"%s","type":"SHORT_PART","platform":"%s","country":"IN","deviceId":"%s","deviceIntegrity":{"rooted":false,"jailbroken":false,"emulator":false}}' \
    "$1" "$PLATFORM" "$FILMYTELL_DEVICE_ID"
}

echo "== 1. v2 episodes (contract)"
call episodes GET "api/v2/mini-series/$MINI_SERIES_ID/episodes"
if [ "$(cat "$WORK/episodes.code")" != 200 ]; then
  echo "  stopped: episode list not available (401 = token, 404 = id not approved)"; exit 1
fi
json episodes "'episodes=%d owned=%s fullyOwned=%s' % (len(d['episodes']), d.get('ownedEpisodes'), d.get('fullyOwned'))"
python3 - "$WORK/episodes" <<'EOF'
import json, sys
d = json.load(open(sys.argv[1]))
need = {'episodeId','episodeNumber','sequence','title','thumbnailUrl','durationSec','coins','freePreview',
        'purchased','locked','available','accessExpiresAt','liked','likes','views','previousEpisodeId','nextEpisodeId'}
for e in d['episodes']:
    missing = need - set(e)
    if missing: print('  MISSING fields in episode', e.get('episodeId'), sorted(missing))
    leaked = [k for k, v in e.items() if isinstance(v, str) and ('.m3u8' in v or 'Signature=' in v)]
    if leaked: print('  MEDIA URL exposed in', e.get('episodeId'), leaked)
ids = [e['episodeId'] for e in d['episodes']]
for a, b in zip(d['episodes'], d['episodes'][1:]):
    if a.get('nextEpisodeId') != b['episodeId']: print('  next/previous chain broken at', a['episodeId'])
print('  contract check done;', len(ids), 'episodes')
EOF
OPEN=$(json episodes "next((e['episodeId'] for e in d['episodes'] if not e['locked']), '')")
LOCKED=$(json episodes "next((e['episodeId'] for e in d['episodes'] if e['locked']), '')")
echo "  accessible episode=${OPEN:-none} locked episode=${LOCKED:-none}"

echo "== 2. state before preparation"
call wallet_before GET "wallet/balance/$FILMYTELL_USER_ID"
BAL_BEFORE=$(cat "$WORK/wallet_before")
VIEWS_BEFORE=$(json episodes "{e['episodeId']: e['views'] for e in d['episodes']}")

if [ -n "$OPEN" ]; then
  echo "== 3. prepare accessible episode $OPEN"
  call prepare_open POST anti-piracy/playback/prepare "$(prepare_body "$OPEN")"
  json prepare_open "'playbackMode=%s prepareOnly=%s sessionId=%s attemptsUsed=%s expiresIn=%ss cookies=%d' % (d.get('playbackMode'), d.get('prepareOnly'), d.get('sessionId'), d.get('attemptsUsed'), (d.get('expiresAtEpochSeconds') or 0) - __import__('time').time().__int__(), len(d.get('cookies') or {}))"
  URL=$(json prepare_open "d.get('signedUrl') or d.get('playbackUrl') or ''")
  COOKIE=$(json prepare_open "d.get('cookieHeader') or ''")
  if [ -n "$URL" ]; then
    read -r c t < <(curl -sS -m 30 -o "$WORK/master" -w "%{http_code} %{time_starttransfer}\n" ${COOKIE:+-H "Cookie: $COOKIE"} "$URL")
    echo "  master playlist with prepared credentials: http=$c ttfb=${t}s (URL and cookies not printed)"
    if [ "${CHECK_EXPIRY:-0}" = 1 ]; then
      sleep 70
      c2=$(curl -sS -m 30 -o /dev/null -w "%{http_code}" ${COOKIE:+-H "Cookie: $COOKIE"} "$URL")
      echo "  same request after 70 s: http=$c2 (expected 403: credentials expired)"
    fi
  fi
fi

if [ -n "$LOCKED" ]; then
  echo "== 4. prepare locked episode $LOCKED (must be refused, must not buy)"
  call prepare_locked POST anti-piracy/playback/prepare "$(prepare_body "$LOCKED")"
fi

if [ -n "$OPEN" ]; then
  echo "== 5. rate limit: 3 more prepares of episode $OPEN (4th overall must be 429)"
  for i in 2 3 4; do call "prepare_repeat_$i" POST anti-piracy/playback/prepare "$(prepare_body "$OPEN")"; done
fi

echo "== 6. state after preparation (nothing may change)"
call wallet_after GET "wallet/balance/$FILMYTELL_USER_ID"
call episodes_after GET "api/v2/mini-series/$MINI_SERIES_ID/episodes"
[ "$BAL_BEFORE" = "$(cat "$WORK/wallet_after")" ] && echo "  wallet: unchanged" || echo "  wallet: CHANGED"
VIEWS_AFTER=$(json episodes_after "{e['episodeId']: e['views'] for e in d['episodes']}")
[ "$VIEWS_BEFORE" = "$VIEWS_AFTER" ] && echo "  views: unchanged" || echo "  views: CHANGED"
[ -n "$LOCKED" ] && json episodes_after "'locked episode still locked: %s' % next(e['locked'] for e in d['episodes'] if str(e['episodeId']) == '$LOCKED')"
echo "done"
