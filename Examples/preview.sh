#!/bin/sh
# Run from the checkout via `make demo`. No snapshot or apply command.
set -eu
umask 077
wh=${1:?pass the path to the release executable}
root="$HOME/.workinghours-headless"
if [ ! -e "$root" ]; then mkdir -m 700 "$root"; fi
[ -d "$root" ] && [ ! -L "$root" ] && [ -O "$root" ] && [ "$(stat -f %Lp "$root")" = 700 ] || {
  printf '%s\n' 'Expected a private workspace (0700).' >&2
  exit 1
}
work=$(mktemp -d "$root/demo.XXXXXXXX")
trap 'rm -f "$work/before.db" "$work/after.db" "$work/plan.json"; rmdir "$work"' EXIT
before="$work/before.db"
after="$work/after.db"
sql() { /usr/bin/sqlite3 -batch -bail -init /dev/null "$@"; }
sql "$before" < Tests/WorkingHoursKitTests/schema.sql
sql "$before" "
  INSERT INTO Projects VALUES(1,'Studio',NULL,'',0,'','',0,0,0);
  INSERT INTO Tags VALUES(2,'Review',0,0,0,'',NULL,'',0,0);
  INSERT INTO WorkUnits VALUES(42,1,18000000000,630822834000000000,'Draft','',630822816000000000);
  INSERT INTO WorkUnitTags VALUES(42,2,NULL);"
original=$(shasum -a 256 "$before")
"$wh" inspect "$before" --id 42 --catalog
"$wh" plan "$before" --id 42 --description 'Design review' > "$work/plan.json"
"$wh" preview "$before" "$after" --plan "$work/plan.json"
"$wh" inspect "$after" --id 42
[ "$(shasum -a 256 "$before")" = "$original" ]
[ "$(sql -readonly "$after" 'SELECT Description, Duration, TagId FROM WorkUnits JOIN WorkUnitTags USING(WorkUnitId) WHERE WorkUnitId=42')" = 'Design review|18000000000|2' ]
printf '%s\n' 'Verified: Draft → Design review. Source unchanged; duration and tag preserved.'
