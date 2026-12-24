#!/usr/bin/env bash
host=$1
[ -z "$host" ] && exit 0

ssh -G -- "$host" 2>/dev/null | awk '
  $1 == "hostname" || $1 == "user" || $1 == "port" || $1 == "proxyjump" || $1 == "proxycommand" || $1 == "forwardagent" {
    key = $1
    $1 = ""
    sub(/^ /, "")
    if ($0 != "" && $0 != "none") {
      printf "\033[36m%-14s\033[0m %s\n", key, $0
    }
  }
  $1 == "identityfile" {
    $1 = ""
    sub(/^ /, "")
    keys[++n] = $0
  }
  END {
    shown = 0
    for (i = 1; i <= n; i++) {
      raw = keys[i]
      expanded = raw
      if (expanded ~ /^~\//) sub(/^~/, ENVIRON["HOME"], expanded)
      if ((getline _ < expanded) >= 0) {
        close(expanded)
        printf "\033[36m%-14s\033[0m %s\n", "identityfile", raw
        shown = 1
      }
    }
    if (!shown && n > 0) {
      printf "\033[36m%-14s\033[0m %s\n", "identityfile", keys[1]
    }
  }
'
