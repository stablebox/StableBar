#!/bin/zsh
state=${STABLEBAR_STATE_DIR:?}
cache="$state/my-zurich-bern-train.answer.json"
stamp="$state/my-zurich-bern-train.asked"

now=$(date +%s)
asked=0
[[ -f "$stamp" ]] && asked=$(stat -f %m "$stamp")

# Ask the website at most once a minute, also after a failure
if (( now - asked >= 60 )); then
  touch "$stamp"
  if curl -sfG --max-time 8 "https://transport.opendata.ch/v1/connections" \
      --data-urlencode "from=Zürich HB" \
      --data-urlencode "to=Bern" \
      --data-urlencode "direct=1" \
      --data-urlencode "transportations[]=train" \
      --data-urlencode "limit=10" \
      -o "$cache.new" && /usr/bin/jq -e '.connections | length > 0' "$cache.new" >/dev/null 2>&1; then
    mv "$cache.new" "$cache"
  else
    rm -f "$cache.new"
  fi
fi

if [[ ! -f "$cache" ]] || (( now - $(stat -f %m "$cache") > 900 )); then
  print -u2 "Can't reach transport.opendata.ch"
  exit 1
fi

/usr/bin/jq -ce '
  def wait: if . < 1 then "now" elif . < 60 then "\(.) min" else "\(. / 60 | floor) h \(. % 60) min" end;
  [ .connections[]
    | .from as $from
    | (first(.sections[] | select(.journey != null) | .journey)) as $j
    | ($from.delay // 0) as $delay
    | ($from.departureTimestamp + $delay * 60) as $at
    | select($at > now - 30)
    | {
        at: $at,
        time: ($from.departureTimestamp | strflocaltime("%H:%M")),
        delay: (if $delay > 0 then "+\($delay)" else "" end),
        line: "\($j.category // "")\($j.number // "")",
        platform: (if ($from.platform // "") != "" then "Pl. \($from.platform)" else "" end),
        minutes: ((($at - now) / 60 | ceil) as $m | if $m < 0 then 0 else $m end)
      }
  ]
  | sort_by(.at)
  | .[0:5]
  | if length == 0 then error("No upcoming trains") else . end
  | .[0] as $next
  | {
      text: "\($next.line) \(if $next.minutes < 60 then ($next.minutes | wait) else $next.time end)",
      tooltip: "\($next.time)\($next.delay | if . == "" then "" else " " + . end) to Bern\(if $next.platform == "" then "" else ", " + $next.platform end)",
      lists: { trains: map({time, delay, line, platform, wait: (.minutes | wait)}) }
    }
    + (if $next.minutes < 10 then { color: "#e5533d" } else {} end)
' "$cache" || { print -u2 "No upcoming trains found"; exit 1; }
