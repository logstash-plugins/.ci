#!/usr/bin/env bash
# Lists workflows that GitHub disabled for inactivity in the plugins shipped
# by active Logstash branches.
# Usage: find-disabled-workflows.sh <logstash-versions.yml>
# Branches are the major.minor of every `snapshots` entry except main. The
# plugin list is every logstash-* gem in those branches' release lockfiles
# that has a repo in the logstash-plugins org.
# Writes a markdown report to $GITHUB_STEP_SUMMARY and sets the `count` and
# `errors` outputs.
set -euo pipefail

versions_file=$1
org=logstash-plugins
summary=${GITHUB_STEP_SUMMARY:-/dev/stdout}
output=${GITHUB_OUTPUT:-/dev/null}

branches=$(ruby -ryaml -e '
  YAML.load_file(ARGV[0])["snapshots"].each { |track, v| puts v.to_s[/\A\d+\.\d+/] unless track == "main" }
' "$versions_file" | sort -u)

gems=""
checked_branches=""
for branch in $branches; do
  if ! lock=$(gh api "repos/elastic/logstash/contents?ref=$branch" \
      --jq '.[] | select(.name | test("^Gemfile\\.jruby-.*\\.lock\\.release$")) | .name' 2>&1); then
    # A snapshot can name a minor whose branch is not cut yet. Any other
    # error would leave that branch's plugins unchecked, so fail.
    if [[ $lock == *"No commit found for the ref"* ]]; then
      echo "::warning::Skipping elastic/logstash@$branch: branch does not exist"
      continue
    fi
    echo "::error::Could not list elastic/logstash@$branch: $lock"
    exit 1
  fi
  if [ -z "$lock" ]; then
    echo "::error::No release lockfile on elastic/logstash@$branch"
    exit 1
  fi
  gems+=$(gh api "repos/elastic/logstash/contents/$lock?ref=$branch" -H 'Accept: application/vnd.github.raw' \
    | awk '/^    logstash-/ {print $1}')$'\n'
  checked_branches+="$branch "
done

org_repos=$(gh api --paginate "orgs/$org/repos?type=public" --jq '.[] | select(.archived | not) | .name')
repos=$(comm -12 <(printf '%s' "$gems" | grep . | sort -u) <(printf '%s\n' "$org_repos" | sort -u))
if [ -z "$repos" ]; then
  echo "::error::No plugins found for Logstash branches: $branches"
  exit 1
fi

count=0
errors=0
lines=""
for repo in $repos; do
  if ! paths=$(gh api --paginate "repos/$org/$repo/actions/workflows" \
      --jq '.workflows[] | select(.state == "disabled_inactivity") | .path' 2>&1); then
    echo "::warning::Could not list workflows for $org/$repo: $paths"
    errors=$((errors + 1))
    continue
  fi
  for path in $paths; do
    count=$((count + 1))
    lines+="- [$repo](https://github.com/$org/$repo/actions) \`${path##*/}\`"$'\n'
  done
done

{
  echo "## Plugin workflows disabled for inactivity"
  echo
  shown=${checked_branches% }
  echo "Checked $(echo "$repos" | wc -l | tr -d ' ') plugins shipped by Logstash ${shown// /, }."
  echo
  if [ "$count" -eq 0 ]; then
    echo "None disabled."
  else
    echo "$count disabled. They ignore push and pull_request until re-enabled from the Actions tab or with \`gh api -X PUT repos/$org/<repo>/actions/workflows/<id>/enable\`."
    echo
    printf '%s' "$lines"
  fi
} >> "$summary"

if [ "$errors" -ne 0 ]; then
  echo "$errors plugin(s) could not be checked. See the warnings in the job log." >> "$summary"
fi

echo "count=$count" >> "$output"
echo "errors=$errors" >> "$output"
