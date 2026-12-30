#!/usr/bin/env bash
# Contract: the plugin.json cleanup keeps name, version, description, author,
# skills and hooks, and still drops keys that Claude Code rejects.
#
# Why: craft lists its nested skills in plugin.json's `skills` field, and
# himalaya-mcp declares its hooks (a pre-send check included) in `hooks`. Both
# cleanup steps listed only name/version/description/author, so each would drop
# skills and hooks whenever it rewrote the file. The Ruby step never did: it used
# Pathname#write, which Homebrew makes refuse to overwrite, and its `rescue` hid
# the error. The stub below repeats that refusal, so a no-op step fails here.
#
# Runs the code shipped in Formula/*.rb (not the generator's source) on a sample
# plugin.json. Scope: formulas with features.schema_cleanup set.

set -u
cd "$(dirname "$0")/.." || exit 2
command -v ruby >/dev/null || { echo "FAIL: ruby is required"; exit 2; }

NAMES=$(python3 -c "
import json
m = json.load(open('generator/manifest.json'))
for n, c in m['formulas'].items():
    if c.get('generated', True) and c.get('features', {}).get('schema_cleanup'):
        print(n)
")

tmp=$(mktemp -d) || exit 2
trap 'rm -rf "$tmp"' EXIT
json="$tmp/.claude-plugin/plugin.json"
mkdir -p "$tmp/.claude-plugin"
fail=0
checked=0

sample() {
    printf '%s\n' '{"name":"p","version":"1.0.0","description":"d","author":{"name":"a"},"skills":["./skills/a/b"],"hooks":{"PreToolUse":[]},"claude_md_budget":100}' > "$json"
}

check() { # <formula> <step>
    python3 - "$json" <<'PY' || { echo "FAIL $1: $2"; fail=1; }
import json, sys
want = {"name": "p", "version": "1.0.0", "description": "d",
        "author": {"name": "a"}, "skills": ["./skills/a/b"],
        "hooks": {"PreToolUse": []}}
got = json.load(open(sys.argv[1]))
if got != want:
    print("  lost: %s  not removed: %s" % (sorted(set(want) - set(got)), sorted(set(got) - set(want))))
    sys.exit(1)
PY
}

for name in $NAMES; do
    f="Formula/${name}.rb"
    checked=$((checked + 1))

    # 1. Ruby step, run by Homebrew after the install
    { cat <<'RUBY'
require "pathname"
# Same behavior as Homebrew's Pathname extensions, active during post_install
module HomebrewWrite
  def write(*)
    raise "Will not overwrite #{self}" if exist?
    super
  end
end
Pathname.prepend(HomebrewWrite)
class Pathname
  def atomic_write(content)
    File.write(to_s, content)
  end
end
RUBY
      echo 'libexec = Pathname.new(ARGV[0])'
      echo 'define_method(:post_install) do'
      awk '/^  def post_install$/{on=1; next} /^  end$/{on=0} on' "$f" | sed 's/return unless/next unless/'
      echo 'end'; echo 'post_install'; } > "$tmp/post_install.rb"
    sample
    ruby "$tmp/post_install.rb" "$tmp" || { echo "FAIL $name: post_install code did not run"; fail=1; }
    check "$name" "post_install"

    # 2. Python step in the user-run <name>-install script
    awk '/if grep -q .claude_md_budget. "\$PLUGIN_JSON"/{on=1} on{print} on && /^ *fi$/{exit}' "$f" > "$tmp/cleanup.sh"
    sample
    PLUGIN_JSON="$json" bash "$tmp/cleanup.sh"
    check "$name" "${name}-install"
done

if [ "$checked" -eq 0 ]; then
    echo "FAIL: no formula with features.schema_cleanup found"; exit 1
fi
[ "$fail" -eq 0 ] && echo "OK: plugin.json keeps its required keys, skills and hooks included ($checked formulas, 2 steps each)"
exit "$fail"
