#!/bin/sh
# The day's line of a share and its change in percent, from Yahoo Finance's chart feed: free and without a key, but
# unofficial. SYMBOL is Yahoo's name for it, such as AAPL, NESN.SW, ^GSPC or EURUSD=X.
set -e

quote=$(curl -fsS --user-agent quote-widget "https://query1.finance.yahoo.com/v8/finance/chart/${SYMBOL:-AAPL}?range=1d&interval=5m")

# An answer without a price fails, and with -e so does an empty one: the widget then keeps its last line.
printf '%s' "$quote" | jq -ce '
  .chart.result[0]
  | if .meta.regularMarketPrice > 0 and .meta.chartPreviousClose > 0 then . else error("Yahoo Finance sent no price") end
  | ((.meta.regularMarketPrice / .meta.chartPreviousClose - 1) * 1000 | round) as $change
  | "\(if $change < 0 then "−" else "+" end)\($change | fabs | "\(. / 10 | floor).\(. % 10)")%" as $percent
  # A graph draws 60 samples between 0 and 1. The feed leaves out the minutes without a trade.
  | [.indicators.quote[0].close[]? | numbers] as $day
  | [range(60) as $i | $day[$i * ($day | length - 1) / 59 | round] | numbers] as $line
  | ($line | min // 0) as $low
  | (($line | max // 0) - $low) as $range
  | {
      text: .meta.symbol,
      tooltip: "\(.meta.longName // .meta.symbol): \(.meta.regularMarketPrice) \(.meta.currency), \($percent) on the day",
      state: (if $change < 0 then "down" else "up" end),
      fields: { change: $percent },
      series: { day: ($line | map(if $range > 0 then (. - $low) / $range else 0.5 end)) }
    }'
