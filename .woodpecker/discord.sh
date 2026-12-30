# Sourced by the pipeline steps that report to Discord: one message per pipeline, edited as each stage finishes.
# Uses Discord's components v2 (a container with text and link buttons). Needs curl, jq and WEBHOOK.
# The state lives in the workspace, which every step of the pipeline shares.
STATE=.discord-state.json

edit() { jq "$@" $STATE > $STATE.tmp && mv $STATE.tmp $STATE; }

dur() { if [ "$1" -ge 60 ]; then echo "$(($1 / 60))m $(($1 % 60))s"; else echo "$1s"; fi; }

# stage <name> <value>: adds a stage, or replaces the value of the one with that name
stage() {
  edit --arg n "$1" --arg v "$2" '(.stages | map(.name) | index($n)) as $k
    | if $k == null then .stages += [{name: $n, value: $v}] else .stages[$k].value = $v end'
}

# link <label> <url>: adds a button, once per label
link() { edit --arg l "$1" --arg u "$2" 'if any(.links[]; .label == $l) then . else .links += [{label: $l, url: $u}] end'; }

# state running|success|failure <headline>
state() {
  case $1 in success) c=3066993 ;; failure) c=15158332 ;; *) c=15105570 ;; esac
  edit --argjson c $c --arg h "$2" '.color = $c | .headline = $h'
}

body() {
  jq -c --arg title "$CI_REPO_NAME $(cat .release-version 2>/dev/null)" \
    --arg msg "$(echo "$CI_COMMIT_MESSAGE" | head -1)" --arg by "$CI_COMMIT_AUTHOR" '
    {flags: 32768, components: [{type: 17, accent_color: .color, components: (
      [{type: 10, content: "### \($title | rtrimstr(" ")) · \(.headline)\n\($msg) · \($by)"}]
      + (if (.stages | length) > 0 then [{type: 14, divider: true, spacing: 1},
          {type: 10, content: (.stages | map("**\(.name)** \(.value)") | join("   ·   "))}] else [] end)
      + [{type: 1, components: (.links[:5] | map({type: 2, style: 5, label: .label, url: .url}))}]
    )}]}' $STATE
}

# pr_tests: adds the PR's button and the time its tests took; they ran on the pull request, not in this pipeline,
# so the time is the gap between the pending and the success status of its test check. Needs GITHUB_TOKEN.
pr_tests() {
  gh() { curl -s -H "Authorization: Bearer $GITHUB_TOKEN" "https://api.github.com/repos/$CI_REPO/$1"; }
  pr=$(gh "commits/$CI_COMMIT_SHA/pulls" | jq -r '.[0] // empty | "\(.number) \(.head.sha)"')
  [ -n "$pr" ] || return 0
  link "PR #${pr%% *}" "https://github.com/$CI_REPO/pull/${pr%% *}"
  tests=$(gh "commits/${pr#* }/statuses?per_page=100" | jq -r '[.[] | select(.context == "ci/woodpecker/pr/test")] as $s
    | ($s | map(select(.state == "success")) | max_by(.created_at)) as $ok
    | if $ok == null then empty else
        ($s | map(select(.state == "pending" and .created_at <= $ok.created_at)) | max_by(.created_at)) as $p
        | if $p == null then empty else ($ok.created_at | fromdateiso8601) - ($p.created_at | fromdateiso8601) end
      end')
  [ -z "$tests" ] || stage "Tests" "$(dur "$tests")"
}

if [ ! -f $STATE ]; then
  echo '{"stages":[],"links":[],"color":15105570,"headline":"running"}' > $STATE
  link "Pipeline #$CI_PIPELINE_NUMBER" "$CI_PIPELINE_URL"
  link "Commit $(echo "$CI_COMMIT_SHA" | cut -c1-7)" "https://github.com/$CI_REPO/commit/$CI_COMMIT_SHA"
fi

# send: posts the message the first time and edits it after that; Discord trouble never fails the pipeline
send() {
  if [ -s .discord-msg ]; then
    body | curl -s -o /dev/null -X PATCH -H 'Content-Type: application/json' -d @- \
      "$WEBHOOK/messages/$(cat .discord-msg)?with_components=true" || true
  else
    body | curl -s -H 'Content-Type: application/json' -d @- "$WEBHOOK?wait=true&with_components=true" \
      | jq -r '.id // empty' > .discord-msg || true
  fi
}
