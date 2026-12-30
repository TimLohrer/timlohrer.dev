# Deploy step: asks Komodo to redeploy $STACK, waits for its result and measures how long $SITE was down.
# Reports every stage to Discord (see discord.sh). Needs API_KEY, API_SECRET, GITHUB_TOKEN, WEBHOOK, STACK, SITE.
. .woodpecker/discord.sh
now() { date +%s; }
api() {
  curl -s -X POST "https://cd.timlohrer.dev/$1" -H 'Content-Type: application/json' \
    -H "X-Api-Key: $API_KEY" -H "X-Api-Secret: $API_SECRET" -d "$2"
}
gh() { curl -s -H "Authorization: Bearer $GITHUB_TOKEN" "https://api.github.com/repos/$CI_REPO/$1"; }

start=$(now)
published=$(cat .t-publish 2>/dev/null || echo "$start")
stage "Build" "$(dur $((published - CI_PIPELINE_STARTED)))"

# the tests ran on the pull request, not here: their time is the gap between its pending and success status
pr=$(gh "commits/$CI_COMMIT_SHA/pulls" | jq -r '.[0] // empty | "\(.number) \(.head.sha)"')
if [ -n "$pr" ]; then
  tests=$(gh "commits/${pr#* }/statuses?per_page=100" | jq -r '[.[] | select(.context == "ci/woodpecker/pr/test")] as $s
    | ($s | map(select(.state == "success")) | max_by(.created_at)) as $ok
    | if $ok == null then empty else
        ($s | map(select(.state == "pending" and .created_at <= $ok.created_at)) | max_by(.created_at)) as $p
        | if $p == null then empty else ($ok.created_at | fromdateiso8601) - ($p.created_at | fromdateiso8601) end
      end')
  [ -n "$tests" ] && stage "Tests" "$(dur "$tests")"
  link "PR #${pr%% *}" "https://github.com/$CI_REPO/pull/${pr%% *}"
fi
stage "Publish" "$(dur $((start - published)))"
stage "Deploy" "running"
state running "deploying"
send

# downtime: polls the site every second until the deploy is done and the site answers again (gives up after 2 min)
rm -f .deploy-done
(
  down=0; since=; done_at=
  while :; do
    t=$(now)
    case $(curl -s -o /dev/null -m 3 -w '%{http_code}' "$SITE") in 2??|3??) up=1 ;; *) up= ;; esac
    if [ -z "$up" ]; then
      [ -n "$since" ] || since=$t
    elif [ -n "$since" ]; then
      down=$((down + t - since)); since=
    fi
    if [ -f .deploy-done ]; then
      [ -n "$done_at" ] || done_at=$t
      if [ -n "$up" ]; then echo $down > .downtime; break; fi
      if [ $((t - done_at)) -ge 120 ]; then echo "$((down + t - since))+" > .downtime; break; fi
    fi
    sleep 1
  done
) &
monitor=$!

answer=$(api execute/DeployStack "{\"stack\":\"$STACK\"}")
id=$(echo "$answer" | jq -r '._id."$oid"? // .id? // empty' 2>/dev/null)
ok=false
if [ -z "$id" ]; then
  echo "Komodo did not start a deploy: $answer"
else
  while [ $(($(now) - start)) -lt 900 ]; do
    update=$(api read/GetUpdate "{\"id\":\"$id\"}")
    if [ "$(echo "$update" | jq -r .status)" = Complete ]; then
      ok=$(echo "$update" | jq -r .success)
      echo "$update" | jq -r '.logs[]? | "--- \(.stage)\n\(.stdout)\(.stderr)"'
      break
    fi
    sleep 3
  done
fi
took=$(dur $(($(now) - start)))
touch .deploy-done
wait $monitor

downtime=$(cat .downtime 2>/dev/null)
case $downtime in
  *+) stage "Downtime" "still down after $(dur "${downtime%+}")" ;;
  0) stage "Downtime" "none" ;;
  "") ;;
  *) stage "Downtime" "~$(dur "$downtime")" ;;
esac

if [ "$ok" = true ] && [ "${downtime%+}" = "$downtime" ]; then
  stage "Deploy" "$took"
  state running "releasing"
  send
else
  stage "Deploy" "failed after $took"
  state failure "deploy failed"
  send
  exit 1
fi
