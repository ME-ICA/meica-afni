#!/usr/bin/env bash
set -euo pipefail

OLD="4.0.0"
NEW="4.0.1"

find . \
  \( -path './.git' -o \
     -path './.venv' -o \
     -path './venv' -o \
     -path './envs' -o \
     -path './micromamba' -o \
     -path './meica-afni-runtime' -o \
     -path './meica-afni-build' -o \
     -path './__pycache__' \) -prune -o \
  -type f \
  \( -name '*.py' -o \
     -name '*.md' -o \
     -name '*.txt' -o \
     -name '*.rst' -o \
     -name '*.yml' -o \
     -name '*.yaml' -o \
     -name '*.toml' -o \
     -name '*.cfg' -o \
     -name '*.ini' -o \
     -name '*.sh' \
  \) \
  -print0 |
while IFS= read -r -d '' file; do
  if grep -q "$OLD" "$file"; then
    echo "Updating $file"
    sed -i.bak "s/${OLD}/${NEW}/g" "$file"
  fi
done

echo
echo "Changed files:"
find . -name '*.bak' -print | sed 's/\.bak$//'

echo
echo "Review changes with:"
echo "  git diff"
echo
echo "Remove backups with:"
echo "  find . -name '*.bak' -delete"
