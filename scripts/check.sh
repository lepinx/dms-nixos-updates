#!/bin/bash
# Update check for the nixosUpdates DMS plugin. Port of the check of
# dmopp/nixos-updates (MIT, Noctalia/Luau reference at
# github.com/noctalia-dev/community-plugins). Copyright and licence notice
# in LICENSE; the apply_expr, nix invocations, lock handling and token
# validation below are ported from the reference scripts/check.sh.
# Changes nothing on the system:
# the updated lock file goes to a temp directory, flake.lock stays as it is,
# nothing is built or installed, git is never run.
#
#   check.sh [--flake-dir DIR] [--configuration NAME] [--packages 0|1]
#            [--token-file PATH] [--ignored-inputs "a,b,c"]
#            [--result-file PATH] [--lock-ttl MINUTES] [--lock-cache PATH]
#
# The resolved upstream lock is cached and reused for --lock-ttl minutes
# (default 60, 0 = always resolve), so repeated checks skip nix flake update
# and stay fast. The cache lives next to the result file as resolved.lock,
# overridable with --lock-cache; it never lives inside the flake directory.
# Without a result file there is nowhere durable to keep it and every run
# resolves anew. Resolving a fresh lock downloads and evaluates the new
# nixpkgs revision, which can take a few minutes; a cached check takes
# seconds.
#
# Prints one JSON object on stdout (valid even on partial failures) and, when
# --result-file is given, writes the same object there — but only when the
# check succeeded, so a failed run never destroys the last known lists:
#
#   {
#     "count": 3,                     package changes + inputs with new commits
#     "packages": [                   told apart by name, so a rename is a
#       {"name": "brave",             removed + an added row
#        "old": "1.97.59", "new": "1.98.60",
#        "kind": "changed",           changed | added | removed
#        "changelog": "https://..."}  meta.changelog of the new version (for
#                                      removed packages the old one), else the
#                                      releases page when meta.homepage is a
#                                      GitHub repository, else null
#     "inputs": [                     direct flake inputs whose locked content
#       {"name": "nixpkgs",           (narHash) changed
#        "source": "github:NixOS/nixpkgs/nixos-25.05",
#        "oldRev": "abc1234", "newRev": "def5678",
#        "oldDate": "...", "newDate": "...",
#        "compareUrl": "https://github.com/NixOS/nixpkgs/compare/abc...def"} ],
#                                      comparison of both locked revisions when
#                                      the source is on GitHub, GitLab or
#                                      Codeberg, else null
#     "keys": ["input:nixpkgs:def5678", "pkg:brave:1.98.60"],
#       one key per pending row, for notify-once-per-fresh-update bookkeeping
#     "fresh": true,                  keys not present in the previous result
#     "lockCached": true,             the updated lock was reused from the
#                                      cache (within the TTL) instead of
#                                      freshly resolved
#     "lockAgeMinutes": 12,           cache age in whole minutes, or null on
#                                      a fresh resolution
#     "error": null,                  or {"code": "...", "message": "..."}
#     "checkedAt": "2025-12-28T10:00:00Z"
#   }
#
# A token file with more than one line is refused with token_format, like any
# other malformed token. Bad invocation (missing option value, unknown option)
# prints usage on stderr and exits 2; runtime errors print the JSON error
# object on stdout and exit 0.
#
# Error codes: token_missing token_format token_owner token_mode token_in-flake
# (the token is refused before any nix call), no_flake, no-lock, lock (with
# rate-limit / bad-token / stale classified in the message), eval, missing-dep,
# internal (a local step such as mktemp failed). On an error the rows still
# list whatever could be computed; "fresh" is false and the result file is not
# written.

set -u
set -o pipefail
# The token check and the nix message patterns ('error:', 'unable to download')
# are locale-dependent; pin the whole script to the C locale.
export LC_ALL=C
umask 077

flake_dir="/etc/nixos"
configuration=""
packages=1
tokenfile=""
ignored_inputs=""
result_file=""
lock_ttl=60
lock_cache=""

err=""
tmp=""

usage() {
	printf 'usage: check.sh [--flake-dir DIR] [--configuration NAME] [--packages 0|1]\n' >&2
	printf '                [--token-file PATH] [--ignored-inputs "a,b,c"]\n' >&2
	printf '                [--result-file PATH] [--lock-ttl MINUTES] [--lock-cache PATH]\n' >&2
}

die_usage() {
	printf 'check.sh: %s\n' "$1" >&2
	usage
	exit 2
}

# One JSON error object on stdout and exit 0: the daemon parses the JSON
# regardless of the failure, so the panel can show the reason. printf, not jq:
# this is also the "jq itself is missing" path. Control characters (newlines
# included) are stripped so the message can never break the JSON object.
emit_error() {
	local stripped_code stripped_msg
	stripped_code=$(printf '%s' "$1" | tr -d '\000-\037\177' | sed 's/["\\]//g')
	stripped_msg=$(printf '%s' "$2" | tr -d '\000-\037\177' | sed 's/["\\]//g')
	printf '{"count":0,"packages":[],"inputs":[],"keys":[],"lockCached":false,"lockAgeMinutes":null,"fresh":false,"error":{"code":"%s","message":"%s"},"checkedAt":"%s"}\n' \
		"$stripped_code" "$stripped_msg" \
		"$(date -u +%Y-%m-%dT%H:%M:%SZ)"
	exit 0
}

command -v jq >/dev/null 2>&1 || emit_error "missing-dep" "jq is required but not installed"
command -v nix >/dev/null 2>&1 || emit_error "missing-dep" "nix is required but not installed"

while [ $# -gt 0 ]; do
	case "$1" in
	--flake-dir)
		[ $# -ge 2 ] || die_usage "--flake-dir requires a value"
		flake_dir=$2
		shift 2
		;;
	--configuration)
		[ $# -ge 2 ] || die_usage "--configuration requires a value"
		configuration=$2
		shift 2
		;;
	--packages)
		[ $# -ge 2 ] || die_usage "--packages requires a value"
		case "$2" in 0 | 1) ;; *) die_usage "--packages must be 0 or 1" ;; esac
		packages=$2
		shift 2
		;;
	--token-file)
		[ $# -ge 2 ] || die_usage "--token-file requires a value"
		tokenfile=$2
		shift 2
		;;
	--ignored-inputs)
		[ $# -ge 2 ] || die_usage "--ignored-inputs requires a value"
		ignored_inputs=$2
		shift 2
		;;
	--result-file)
		[ $# -ge 2 ] || die_usage "--result-file requires a value"
		result_file=$2
		shift 2
		;;
	--lock-ttl)
		[ $# -ge 2 ] || die_usage "--lock-ttl requires a value"
		case "$2" in '' | *[!0-9]*) die_usage "--lock-ttl must be a non-negative integer (minutes)" ;; esac
		lock_ttl=$2
		shift 2
		;;
	--lock-cache)
		[ $# -ge 2 ] || die_usage "--lock-cache requires a value"
		lock_cache=$2
		shift 2
		;;
	--help | -h)
		usage
		exit 0
		;;
	*)
		die_usage "unknown option: $1"
		;;
	esac
done

if [ -n "$flake_dir" ]; then
	resolved=$(readlink -f -- "$flake_dir" 2>/dev/null) || resolved=""
	# With /etc/nixos as a link to the repository elsewhere, Nix refuses a
	# --reference-lock-file under a symlinked ancestor.
	[ -z "$resolved" ] || flake_dir=$resolved
fi
if [ ! -d "$flake_dir" ]; then
	emit_error "no_flake" "flake directory does not exist: $flake_dir"
fi

# Reads the optional GitHub token, refusing anything that could leak it or
# smuggle in settings: it must be the user's own file, readable by nobody else,
# outside the flake (Nix copies flake directories to the world-readable store),
# and a single token of plain characters (it ends up in a Nix config, where a
# line break would start a new setting). Validated before any nix call.
token=""
check_token() {
	[ -n "$tokenfile" ] || return 0
	if [ ! -f "$tokenfile" ]; then
		TOKEN_ERR_CODE="token_missing"
		TOKEN_ERR_MSG="token file does not exist: $tokenfile"
		return 1
	fi
	case "$(readlink -f -- "$tokenfile" 2>/dev/null)" in
	"$flake_dir"/*)
		TOKEN_ERR_CODE="token_in-flake"
		TOKEN_ERR_MSG="token file must live outside the flake directory"
		return 1
		;;
	esac
	if [ "$(stat -L -c %u -- "$tokenfile")" != "$(id -u)" ]; then
		TOKEN_ERR_CODE="token_owner"
		TOKEN_ERR_MSG="token file must be owned by the invoking user"
		return 1
	fi
	case "$(stat -L -c %a -- "$tokenfile")" in
	400 | 600) ;;
	*)
		TOKEN_ERR_CODE="token_mode"
		TOKEN_ERR_MSG="token file must have mode 400 or 600"
		return 1
		;;
	esac
	# The whole file is read: a second line (or any line break inside) is a
	# token_format refusal, not something head silently cuts off.
	value=$(tr -d '\r' < "$tokenfile")
	case "$value" in
	"" | *$'\n'* | *[!A-Za-z0-9_]*)
		TOKEN_ERR_CODE="token_format"
		TOKEN_ERR_MSG="token must be exactly one line of [A-Za-z0-9_]"
		return 1
		;;
	esac
	if [ "${#value}" -gt 255 ]; then
		TOKEN_ERR_CODE="token_format"
		TOKEN_ERR_MSG="token is longer than 255 characters"
		return 1
	fi
	token=$value
	return 0
}

check_token || emit_error "$TOKEN_ERR_CODE" "$TOKEN_ERR_MSG"

tmp=$(mktemp -d "${XDG_RUNTIME_DIR:-/tmp}/nixos-updates.XXXXXX") || \
	emit_error "internal" "could not create a temporary directory"
trap 'rm -rf -- "$tmp"' EXIT
err="$tmp/stderr"

# Where the resolved upstream lock is cached: next to the result file by
# default (outside the flake; the default /etc/nixos is resolved above),
# overridable, and a per-run temp file without a result file so that path
# keeps resolving on every run.

# Every nix call has a time limit (6 minutes; the whole script tops out at
# three calls = 18 minutes, within the daemon's 20-minute kill) and no stdin.
# Settings that would widen what the not-yet-accepted input code can do are
# off here, whatever nix.conf says: no nixConfig from the flake, no
# builtins.exec. max-jobs 0 without builders: nothing is built; a build the
# evaluation asks for (import from derivation) only comes from a binary cache,
# else the evaluation fails.
run_nix() {
	minutes=$1
	shift
	timeout -k 30 "${minutes}m" nix \
		--extra-experimental-features nix-command \
		--extra-experimental-features flakes \
		--option accept-flake-config false \
		--option allow-unsafe-native-code-during-evaluation false \
		--option max-jobs 0 \
		--option builders "" \
		"$@" </dev/null
}

error_code=""
error_msg=""

if [ -n "$lock_cache" ]; then
	cache_path=$lock_cache
elif [ -n "$result_file" ]; then
	cache_path="$(dirname -- "$result_file")/resolved.lock"
else
	cache_path=$tmp/resolved.lock
fi
case "$(readlink -m -- "$cache_path" 2>/dev/null)" in
"$flake_dir" | "$flake_dir"/*)
	emit_error "internal" "the lock cache must live outside the flake directory"
	;;
esac

lock_file=""
lock_cached=false
lock_age_min=""

# nix flake update, with the token if there is one. The token goes through the
# environment of this one process, never onto a command line (where every user
# could read it with ps), and in a subshell, so the evaluations below, which
# run code of revisions not accepted yet, never get it.
update_lock() {
	(
		if [ -n "$token" ]; then
			NIX_CONFIG="${NIX_CONFIG:+$NIX_CONFIG
}extra-access-tokens = github.com=$token"
			export NIX_CONFIG
		fi
		# stdout goes to the stderr file too: it must never reach this script's
		# stdout, where the daemon expects exactly one JSON object.
		run_nix 6 flake update --flake "$flake_dir" --output-lock-file "$tmp/new.lock" >"$err" 2>&1
	)
	return $?
}

# Nix keeps going when it cannot ask an input for its latest revision: it
# warns, uses what it knew before and exits with 0. Then the new lock proves
# nothing, so this counts as a failure. By code, as the raw message contains
# the IP.
stale_lock() {
	grep -q 'unable to download' "$err" || return 1
	if grep -q 'rate limit' "$err"; then
		ERROR_MSG="could not reach GitHub (rate limit); the updated lock would only repeat cached revisions"
	elif grep -q 'HTTP error 401' "$err"; then
		ERROR_MSG="GitHub rejected the access token (401); the updated lock would only repeat cached revisions"
	else
		ERROR_MSG="could not download input revisions (offline?); the updated lock would only repeat cached revisions"
	fi
	return 0
}

# Name, version, changelog and homepage of each package. Entries that fail to
# evaluate (broken, unfree without permission) are skipped instead of failing
# the whole list; a missing changelog or homepage just stays "". The diff below
# turns changelog and homepage into the row's changelog link. Ported from the
# reference check.sh pkgexpr/apply.
apply_expr='c: let
  text = x: let r = builtins.tryEval (if builtins.isString x then x
    else if builtins.isList x && x != [ ] && builtins.isString (builtins.head x) then builtins.head x
    else "");
  in if r.success then r.value else "";
  pkg = p: let
    info = (if p ? pname then { n = p.pname; v = p.version or ""; }
      else let d = builtins.parseDrvName (p.name or ""); in { n = d.name; v = d.version; })
      // { c = text (p.meta.changelog or ""); h = text (p.meta.homepage or ""); };
    r = builtins.tryEval (builtins.deepSeq info info);
  in if r.success then [ r.value ] else [ ];
  list = x: let r = builtins.tryEval x; in if r.success && builtins.isList r.value then r.value else [ ];
  kernel = builtins.tryEval c.boot.kernelPackages.kernel;
  homeUsers = builtins.tryEval (builtins.attrValues (c.home-manager.users or { }));
  home = if homeUsers.success then builtins.concatMap (u: list (u.home.packages or [ ])) homeUsers.value else [ ];
in builtins.concatMap pkg (list c.environment.systemPackages ++ (if kernel.success then [ kernel.value ] else [ ]) ++ home)'

# evaluates a package list into $2, on the current side (old) or the updated
# one (new). Always both sides with the configuration as it is now, so that an
# edit of the configuration never looks like an update; Nix's own caches keep
# this cheap when nothing changed. The updated side uses the resolved lock,
# freshly updated or from the cache.
evaluate() {
	side=$1
	result=$2
	[ "$side" = new ] && lock="$lock_file" || lock="$flake_dir/flake.lock"
	set -- --reference-lock-file "$lock"
	if run_nix 6 eval --json --no-write-lock-file "$@" \
		"$flake_dir#nixosConfigurations.\"$configuration\".config" --apply "$apply_expr" >"$result.tmp" 2>"$err"; then
		mv "$result.tmp" "$result"
		return 0
	fi
	rm -f -- "$result.tmp" "$result"
	return 1
}

inputs_json="[]"
error_json="null"

if [ ! -f "$flake_dir/flake.lock" ]; then
	error_code="no-lock"
	error_msg="no flake.lock in $flake_dir"
else
	# A cached resolved lock within the TTL stands in for nix flake update:
	# the expensive step (downloading and evaluating a new nixpkgs revision)
	# is only paid once per TTL, not on every check.
	if [ "$lock_ttl" -gt 0 ] && [ -s "$cache_path" ]; then
		now_s=$(date +%s)
		mtime=$(stat -c %Y -- "$cache_path" 2>/dev/null) || mtime=""
		age=$((now_s - ${mtime:-0}))
		if [ "$age" -ge 0 ] && [ "$age" -le $((lock_ttl * 60)) ]; then
			lock_file=$cache_path
			lock_cached=true
			lock_age_min=$((age / 60))
		fi
	fi

	if [ -z "$lock_file" ]; then
		if ! update_lock; then
			error_code="lock"
			error_msg=$(grep -m 1 'error:' "$err" | tr '\n\t' '  ' | cut -c1-300)
			[ -n "$(printf '%s' "$error_msg" | tr -d '[:space:]')" ] || error_msg="nix flake update failed"
		elif stale_lock; then
			error_code="lock"
			error_msg="$ERROR_MSG"
		elif [ ! -s "$tmp/new.lock" ]; then
			error_code="lock"
			error_msg="nix flake update produced no lock file"
		else
			lock_file=$tmp/new.lock
			# Install the freshly resolved lock as the next run's cache,
			# atomically and only after the whole resolution succeeded.
			if [ "$cache_path" != "$tmp/new.lock" ]; then
				cache_dir=$(dirname -- "$cache_path")
				mkdir -p -- "$cache_dir" 2>/dev/null || cache_dir=""
				if [ -n "$cache_dir" ] \
					&& cp -- "$tmp/new.lock" "$cache_path.tmp" 2>/dev/null \
					&& mv -f -- "$cache_path.tmp" "$cache_path" 2>/dev/null; then
					:
				else
					rm -f -- "$cache_path.tmp"
				fi
			fi
		fi
	fi

	if [ -z "$error_code" ]; then
		same=1
		cmp -s "$flake_dir/flake.lock" "$lock_file" || same=0

		# Direct inputs whose locked content differs, as jq over the two locks.
		# Inputs that follow another one (lists in the lock) are left out, they
		# show up under that one. Ignored inputs are matched by exact name.
		if ! inputs_json=$(jq -n \
			--slurpfile old "$flake_dir/flake.lock" \
			--slurpfile new "$lock_file" \
			--arg ignored "$ignored_inputs" '
			def creds: gsub("//[^/@]*@"; "//");
			# Only plain http(s) URLs pass: a host, then an optional port or a
			# path, query or fragment. That rules out file://, local paths, a
			# leading dash xdg-open could take for an option, and shell
			# metacharacters, should a browser wrapper be careless.
			def safeurl:
			  if (type != "string") or (length > 2048) then null
			  else . as $u
			    | (capture("^https?://[A-Za-z0-9][A-Za-z0-9.-]*(?<rest>.*)$")? // null) as $m
			    | if $m == null then null
			      elif ($m.rest | test("^(:[0-9]+)?([/?#].*)?$") | not) then null
			      elif ($m.rest | test("[^A-Za-z0-9._~:/?#@+,=%&\\[\\]-]")) then null
			      else $u
			      end
			  end;
			# Web page with the commits between both locked revisions, where the
			# source is on a known forge. Self-hosted instances (the host
			# attribute) use their own base; git inputs with a forge URL keep
			# the convention of that host.
			def compareurl($orig; $ol; $nl):
			  ($ol.rev // "") as $or | ($nl.rev // "") as $nr
			  | if ($orig | type) != "object" then null
			    elif $or == "" or $nr == "" then null
			    else
			      (($orig.type // "") as $t
			       | if (($t == "github") or ($t == "gitlab") or ($t == "codeberg"))
			            and (($orig.owner // "") != "") and (($orig.repo // "") != "")
			         then (($orig.host // "") as $h
			               | (if $h != "" then "https://" + $h
			                  elif $t == "github" then "https://github.com"
			                  elif $t == "gitlab" then "https://gitlab.com"
			                  else "https://codeberg.org" end)
			               | {b: ., o: $orig.owner, r: $orig.repo,
			                  sep: (if $t == "gitlab" then "/-/compare/" else "/compare/" end)})
			         elif $t == "git"
			         then (($orig.url // "") | creds
			               | capture("^https?://(?<h>github\\.com|gitlab\\.com|codeberg\\.org)/(?<o>[^/?#]+)/(?<r>[^/?#]+)")? // null)
			               | if . == null then null
			                 else {b: ("https://" + .h),
			                       o: .o, r: (.r | sub("\\.git$"; "")),
			                       sep: (if (.h | startswith("gitlab")) then "/-/compare/" else "/compare/" end)} end
			         else null end) as $c
			      | if $c == null then null
			        else ($c.b + "/" + $c.o + "/" + $c.r + $c.sep + $or + "..." + $nr | safeurl) end
			    end;
			def srcnode($o):
			  if $o == null then ""
			  elif ($o.owner? != null and $o.repo? != null) then
			    (($o.type // "") + ":" + $o.owner + "/" + $o.repo
			     + (if $o.ref? != null then "/" + $o.ref else "" end))
			  else (($o.url // $o.path // $o.type // "") | tostring | creds) end;
			def shortrev($locked):
			  if ($locked.rev? | type) == "string" then ($locked.rev | .[0:7])
			  elif ($locked.url? | type) == "string" then
			    (($locked.url | creds) | split("/") | last | sub("\\?.*"; ""))
			  else "" end;
			($ignored | split("[\n,]"; null) | map(gsub("^\\s+|\\s+$"; "")) | select(length > 0)) as $ig |
			($old[0].nodes[$old[0].root].inputs // {}) as $ri |
			($new[0].nodes[$new[0].root].inputs // {}) as $rj |
			[ $ri | to_entries[]
			  | select((.value | type) == "string")
			  | .key as $name
			  | ($rj[$name]? // null) as $nk
			  | select($nk != null and ($nk | type) == "string")
			  | ($old[0].nodes[.value] // {}) as $on
			  | ($new[0].nodes[$nk] // {}) as $nn
			  | ($on.locked // {}) as $ol
			  | ($nn.locked // {}) as $nl
			  | select($ol.narHash != $nl.narHash)
			  | select(($ig | index($name)) == null)
			  | { name: $name,
			      source: srcnode($nn.original // $on.original),
			      oldRev: shortrev($ol), newRev: shortrev($nl),
			      oldDate: (if ($ol.lastModified // 0) > 0 then ($ol.lastModified | todate) else "" end),
			      newDate: (if ($nl.lastModified // 0) > 0 then ($nl.lastModified | todate) else "" end),
			      compareUrl: compareurl(($nn.original // $on.original) // {}; $ol; $nl) } ]
			| sort_by(.name | ascii_downcase)' 2>"$err"); then
			inputs_json="[]"
			error_code="lock"
			error_msg="could not compare flake.lock with the updated lock: $(head -n 1 "$err" | cut -c1-300)"
		fi
	fi

	# environment.systemPackages, the kernel and the home.packages of every
	# Home Manager user, evaluated under both locks. Nothing to update: same
	# locks, same packages — the old side is reused instead of a second eval.
	if [ "$packages" = "1" ] && [ -z "$error_code" ]; then
		[ -n "$configuration" ] || configuration=$(cat /proc/sys/kernel/hostname 2>/dev/null)
		if [ -z "$configuration" ]; then
			error_code="eval"
			error_msg="no NixOS configuration name given and the hostname is empty"
		else
			if ! evaluate old "$tmp/old.json"; then
				error_code="eval"
				error_msg=$(grep -m 1 'error:' "$err" | tr '\n\t' '  ' | cut -c1-300)
				[ -n "$(printf '%s' "$error_msg" | tr -d '[:space:]')" ] || error_msg="nix eval of the current configuration failed"
			elif [ "$same" = 1 ]; then
				cp -- "$tmp/old.json" "$tmp/new.json"
			elif ! evaluate new "$tmp/new.json"; then
				error_code="eval"
				error_msg=$(grep -m 1 'error:' "$err" | tr '\n\t' '  ' | cut -c1-300)
				[ -n "$(printf '%s' "$error_msg" | tr -d '[:space:]')" ] || error_msg="nix eval of the updated configuration failed"
			fi
		fi
	fi
fi

# Packages whose version changes, appears or disappears; a rename shows up as
# removed plus added, since packages are told apart by name. The lists go to
# jq through temp files (--slurpfile), not the command line, where a large
# configuration could run into ARG_MAX.
packages_json="[]"
if [ -s "$tmp/old.json" ] && [ -s "$tmp/new.json" ] \
	&& [ "$(cat -- "$tmp/old.json")" != "[]" ] && [ "$(cat -- "$tmp/new.json")" != "[]" ]; then
	if ! packages_json=$(jq -n \
		--slurpfile old "$tmp/old.json" \
		--slurpfile new "$tmp/new.json" '
		# Same safeurl rule as the input comparison above.
		def safeurl:
		  if (type != "string") or (length > 2048) then null
		  else . as $u
		    | (capture("^https?://[A-Za-z0-9][A-Za-z0-9.-]*(?<rest>.*)$")? // null) as $m
		    | if $m == null then null
		      elif ($m.rest | test("^(:[0-9]+)?([/?#].*)?$") | not) then null
		      elif ($m.rest | test("[^A-Za-z0-9._~:/?#@+,=%&\\[\\]-]")) then null
		      else $u
		      end
		  end;
		# Where to read what changed: the changelog, often for exactly the new
		# version, else the releases page when the homepage is a GitHub
		# repository. The link comes from the new side; for removed packages
		# only the old one still carries metadata.
		def changesurl($m):
		  if $m == null then null
		  else (($m.c // "") | safeurl) as $c
		    | if $c != null then $c
		      else (($m.h // "")
		            | capture("^https?://github\\.com/(?<repo>[A-Za-z0-9._-]+/[A-Za-z0-9._-]+)")? // null) as $h
		        | if $h == null then null
		          else ("https://github.com/" + ($h.repo | sub("\\.git$"; "")) + "/releases" | safeurl)
		          end
		      end
		  end;
		def index($l):
		  ($l // [])
		  | map(select(.n != ""))
		  | group_by(.n)
		  | map({key: .[0].n, value: (map(.v) | unique | sort | join(", "))})
		  | from_entries;
		# name -> the first non-empty changelog / homepage seen.
		def metas($l):
		  ($l // [])
		  | map(select(.n != ""))
		  | group_by(.n)
		  | map({key: .[0].n,
		         value: {c: (map(.c // "") | map(select(. != "")) | .[0] // ""),
		                h: (map(.h // "") | map(select(. != "")) | .[0] // "")}})
		  | from_entries;
		(index($old[0])) as $o | (index($new[0])) as $n |
		(metas($old[0])) as $om | (metas($new[0])) as $nm |
		[ ($o | keys_unsorted[]) as $name
		  | if $n | has($name) | not then {name: $name, old: $o[$name], new: "", kind: "removed", changelog: changesurl($om[$name])}
		    elif $o[$name] != $n[$name] then {name: $name, old: $o[$name], new: $n[$name], kind: "changed", changelog: changesurl($nm[$name])}
		    else empty end ] as $side1 |
		[ ($n | keys_unsorted[]) as $name
		  | select(($o | has($name)) | not)
		  | {name: $name, old: "", new: $n[$name], kind: "added", changelog: changesurl($nm[$name])} ] as $side2 |
		($side1 + $side2) | sort_by(.name | ascii_downcase)'); then
		packages_json="[]"
		error_code=${error_code:-eval}
		error_msg=${error_msg:-"could not compare package lists"}
	fi
fi

if [ -n "$error_code" ]; then
	error_json=$(jq -n --arg code "$error_code" --arg message "$error_msg" '{code: $code, message: $message}')
fi

checkedAt=$(date -u +%Y-%m-%dT%H:%M:%SZ)

lock_cached_json=false
[ "$lock_cached" = true ] && lock_cached_json=true
lock_age_json=null
[ -n "$lock_age_min" ] && lock_age_json=$lock_age_min

# One key per pending row, compared against the previous result to notify only
# about updates not seen before (the reference service's updateKeys/notifyNew).
# The result file is only overwritten by a complete, healthy result, so a
# failed check keeps the last known lists as previous keys.
result=$(jq -n \
	--argjson packages "$packages_json" \
	--argjson inputs "$inputs_json" \
	--argjson error "$error_json" \
	--arg checkedAt "$checkedAt" \
	--argjson lockCached "$lock_cached_json" \
	--argjson lockAgeMinutes "$lock_age_json" '
	{count: (($packages | length) + ($inputs | length)),
	 packages: $packages, inputs: $inputs,
	 keys: ([($inputs[] | "input:" + .name + ":" + .newRev),
	         ($packages[] | "pkg:" + .name + ":" + .new)] | sort),
	 lockCached: $lockCached, lockAgeMinutes: $lockAgeMinutes,
	 error: $error, checkedAt: $checkedAt}')

# fresh is computed against the previous result BEFORE the file is overwritten
# by this run.
prev_keys="null"
if [ -n "$result_file" ] && [ -f "$result_file" ] && jq -e . "$result_file" >/dev/null 2>&1; then
	prev_keys=$(jq -c '.keys // []' "$result_file" 2>/dev/null) || prev_keys="null"
fi

if [ -n "$error_code" ]; then
	# A failed check may still carry partial keys; they must never read as
	# fresh, whatever the previous state says.
	result=$(printf '%s' "$result" | jq -c '. + {fresh: false}')
elif [ "$prev_keys" != "null" ]; then
	result=$(printf '%s' "$result" | jq -c --argjson seen "$prev_keys" '
		. + {fresh: ((.keys - $seen) | length > 0)}')
else
	result=$(printf '%s' "$result" | jq -c '. + {fresh: ((.count > 0) and .error == null)}')
fi

# The state file holds the final result including fresh, so a restart shows
# the last check immediately and notifications do not repeat.
if [ "$error_json" = "null" ] && [ -n "$result_file" ]; then
	result_dir=$(dirname -- "$result_file")
	mkdir -p -- "$result_dir" 2>/dev/null || result_dir=""
	written=0
	if [ -n "$result_dir" ] && printf '%s\n' "$result" >"$result_file.tmp" 2>/dev/null; then
		if mv -f -- "$result_file.tmp" "$result_file" 2>/dev/null; then
			written=1
		fi
	fi
	[ "$written" = 1 ] || rm -f -- "$result_file.tmp"
fi

printf '%s\n' "$result"
exit 0
