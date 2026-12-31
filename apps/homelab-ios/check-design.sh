#!/usr/bin/env bash
# Finds sizes and colours that bypass the design system in DESIGN.md, and product names in the app.
set -euo pipefail
cd "$(dirname "$0")"

core=../homelab-core/Sources/HomelabCore/Design
failed=0

check() {
  local message=$1 pattern=$2 exempt=$3 matches
  matches=$(find Sources "$core" -name '*.swift' -print0 \
    | xargs -0 grep -HnE "$pattern" | grep -vE "$exempt" || true)
  if [ -n "$matches" ]; then
    printf '%s\n%s\n\n' "$message" "$matches"
    failed=1
  fi
}

step='(1|3|5|6|7|9|1[013-5789]|2[1-35-9]|3[013-9]|[4-9][0-9]|[0-9]{3,})'
check 'Use a step on the spacing scale: 2, 4, 8, 12, 16, 20, 24 or 32.' \
  "([sS]pacing: |\.padding\((\.[a-z]+, )?)$step([^0-9]|$)" '^$'
check 'Use Metrics.corner on a card, or Metrics.innerCorner inside one.' \
  'cornerRadius: [0-9]' '^$'
check 'Use RowDivider, so the line starts where the text starts.' \
  'Divider\(\)\.|Rectangle\(\)\.fill\(palette\.border' 'PullRequestDescriptionView\.swift'
check 'Use .homelabProminent. White text on the dark accent is hard to read.' \
  'borderedProminent|foregroundStyle\(\.white\)' 'PullRequestDescriptionView\.swift'
check 'Use a Typeface or WidgetTypeface style, so text follows the text size setting.' \
  '\.font\(\.system\(' 'Sources/HomelabApp/(Components|HomeView|ProfileView)\.swift'
check 'Use a palette colour, so light and dark stay in step.' \
  'foregroundStyle\(\.(secondary|primary|red|green)\)|Color\.accentColor' 'Sources/HomelabWidget/'

check 'Show a skeleton for content that has not arrived. See Loading in DESIGN.md.' \
  'LoadingRow|ProgressView\(("|title)' 'PullRequestDescriptionView\.swift'

# Products belong behind the server's media ports. The Keychain names stay, to keep people signed in.
products=$(grep -rniE '(^|[^a-z])(seerr|plex|qbittorrent|sonarr|radarr)' Sources/HomelabApp ../homelab-core/Sources \
  | grep -vE '(plex-library|seerr-session|plex\.clientIdentifier)|DemoTransports\.swift' || true)
if [ -n "$products" ]; then
  printf 'Name the subject, such as media or downloads, and not the product behind it.\n%s\n\n' "$products"
  failed=1
fi

exit "$failed"
