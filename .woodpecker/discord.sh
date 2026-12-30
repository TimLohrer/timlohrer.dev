# Sourced by the deploy and release steps: one Discord message per deploy, edited as each stage finishes.
# Needs curl, jq and WEBHOOK. The state lives in the workspace, which every step of the pipeline shares.
STATE=.discord-state.json

dur() { if [ "$1" -ge 60 ]; then echo "$(($1 / 60))m $(($1 % 60))s"; else echo "$1s"; fi; }

# stage <name> <value>: adds a field, or replaces the value of the one with that name
stage() {
  [ -f $STATE ] || echo '{"fields":[],"color":15105570}' > $STATE
  jq --arg n "$1" --arg v "$2" '(.fields | map(.name) | index($n)) as $k
    | if $k == null then .fields += [{name: $n, value: $v, inline: true}] else .fields[$k].value = $v end' $STATE > $STATE.tmp
  mv $STATE.tmp $STATE
}

# color running|success|failure
color() {
  case $1 in success) c=3066993 ;; failure) c=15158332 ;; *) c=15105570 ;; esac
  jq --argjson c $c '.color = $c' $STATE > $STATE.tmp && mv $STATE.tmp $STATE
}

body() {
  ts=$(date -u -d "@$CI_PIPELINE_STARTED" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u +%Y-%m-%dT%H:%M:%SZ)
  jq -c --arg t "$CI_REPO_NAME $(cat .release-version 2>/dev/null)" --arg u "$CI_PIPELINE_URL" --arg ts "$ts" \
    --arg d "$(echo "$CI_COMMIT_MESSAGE" | head -1)
by $CI_COMMIT_AUTHOR" --arg f "Pipeline #$CI_PIPELINE_NUMBER" \
    '{embeds: [{title: $t, url: $u, description: $d, color: .color, fields: .fields, footer: {text: $f}, timestamp: $ts}]}' $STATE
}

# send: posts the message the first time and edits it after that; Discord trouble never fails the pipeline
send() {
  if [ -s .discord-msg ]; then
    body | curl -s -o /dev/null -X PATCH -H 'Content-Type: application/json' -d @- "$WEBHOOK/messages/$(cat .discord-msg)" || true
  else
    body | curl -s -H 'Content-Type: application/json' -d @- "$WEBHOOK?wait=true" | jq -r '.id // empty' > .discord-msg || true
  fi
}
