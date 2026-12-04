#!/usr/bin/env bash
set -euo pipefail

# Fails if a workflow or composite action uses a Python version that has
# passed its end-of-life date (see https://endoflife.date/python).

today=$(date +%F)
found_eol=false

# 1. Download the release and end-of-life dates for every Python version.
releases=$(curl -sSf https://endoflife.date/api/python.json)

# 2. Work out the newest supported Python, to suggest as the upgrade.
latest=$(jq -r --arg today "$today" \
  '[.[] | select(.releaseDate <= $today and .eol > $today)][0].cycle' <<< "$releases")

# 3. Check every workflow file and composite action.
while read -r file; do

  # Each line that sets python-version, e.g.  17:        python-version: "3.8"
  while IFS=: read -r line_number text; do

    # Ignore any comment on the line, then check each version number on it.
    while read -r version; do

      eol=$(jq -r --arg version "$version" '.[] | select(.cycle == $version) | .eol' <<< "$releases")

      if [[ -n "$eol" && "$eol" < "$today" ]]; then
        echo "::error file=${file#./},line=${line_number}::Python ${version} reached end of life on ${eol}. Upgrade to ${latest}."
        found_eol=true
      fi

    done < <(grep -oE '[0-9]+\.[0-9]+' <<< "${text%%#*}")

  done < <(grep -n 'python-version:' "$file")

done < <(find . -type f \( -path './.github/workflows/*' -o -name action.yml -o -name action.yaml \) -not -path '*/node_modules/*')

# 4. Fail the step if any version was end of life.
if [[ "$found_eol" == true ]]; then
  exit 1
fi
