#!/usr/bin/env bash
# Runs ON a box (piped through ssh by netchaos.sh, or directly on dev02). Impairs only UDP traffic
# to given ip:port pairs, never the interface: a prio qdisc sends everything to band 1 (plain),
# and u32 filters send dport matches to band 3 and sport matches to band 2, each with its own netem,
# so on lo (both directions on one device) a rate or a queue limit is still per direction. Every apply arms a detached
# watchdog that removes the qdisc after MAXSEC even if the controller and its ssh are gone.
# Only netchaos's own prio qdisc (handle 7e57:) counts as dirty. A shaper that is already there (a deliberate htb on the
# uplink) is left alone: the prio goes under the htb's default class (its leaf) instead of at the root, so the shaper keeps
# shaping and the impairment still applies to the matched traffic; clear removes only that leaf. A root that is neither a
# plain default qdisc nor an htb with a default class, a missing sudo/tc, or an unreadable qdisc list fails loudly (exit 2).
#
#   netchaos_tc.sh check DEV
#   netchaos_tc.sh apply DEV MAXSEC "NETEM ARGS" ip=A.B.C.D,dport=P|ip=A.B.C.D,sport=P ...
#   netchaos_tc.sh netem DEV "NETEM ARGS"       change the impairment in place (blackout)
#   netchaos_tc.sh clear DEV
set -u
TC=(sudo -n tc)
MAJOR=7e57
MINOR=7e58
MINOR_SPORT=7e59
action=${1:?action}
dev=${2:?device}
pidfile=/tmp/netchaos_wd_$dev.pid

# One read of the qdisc list; a tc that cannot run is an error, never "clean".
QD=""
read_qd() { QD=$("${TC[@]}" qdisc show dev "$dev" 2>&1) || { echo "tc[$dev]: cannot read the qdisc list (sudo -n tc failed): $QD"; exit 2; }; }
ours() { read_qd; grep -q "qdisc prio $MAJOR:" <<<"$QD"; }
# Where our prio hangs: "root", or the htb class it replaced the leaf of ("1:10").
our_parent() { sed -n "s/.*qdisc prio $MAJOR: \(root\|parent [^ ]*\).*/\1/p" <<<"$QD" | head -1 | sed 's/^parent //'; }
foreign_root() { grep -m1 ' root ' <<<"$QD" | grep -v "qdisc prio $MAJOR:"; }

del_ours() {
	local p; read_qd; p=$(our_parent)
	[[ -n $p ]] || return 0
	if [[ $p == root ]]; then "${TC[@]}" qdisc del dev "$dev" root; else "${TC[@]}" qdisc del dev "$dev" parent "$p"; fi
}

report() {
	read_qd
	echo "tc[$dev]: $(head -1 <<<"$QD")"
	if ours; then echo "tc[$dev]: IMPAIRED"; else echo "tc[$dev]: clean"; fi
}

case $action in
check)
	report
	ours && { echo "tc[$dev]: a netchaos qdisc is still installed (left by an earlier run); clear it"; exit 1; }
	# A shaper that is not ours is benign (apply works under it); say so instead of calling it dirty.
	f=$(foreign_root) && [[ -n $f ]] && case $f in
		*" noqueue "*|*" mq "*|*" pfifo_fast "*|*" fq_codel "*|*" fq "*) ;;
		*) echo "tc[$dev]: existing shaper left alone: ${f#qdisc }" ;;
	esac
	exit 0
	;;
apply)
	maxsec=$3 netem=$4
	shift 4
	ours && { echo "tc[$dev]: refusing, a netchaos qdisc is already installed"; exit 2; }
	root=$(foreign_root)
	parent=root
	case $root in
		*" noqueue "*|*" mq "*|*" pfifo_fast "*|*" fq_codel "*|*" fq "*) ;;
		*"qdisc htb "*)
			# The default class of the htb is where unclassified traffic (the game's UDP) lands.
			dflt=$(sed -n 's/.* default 0x\([0-9a-f]*\).*/\1/p' <<<"$root")
			h=$(sed -n 's/^qdisc htb \([0-9a-f]*\):.*/\1/p' <<<"$root")
			if [[ -z $dflt || $dflt == 0 || -z $h ]]; then echo "tc[$dev]: refusing, the htb root has no default class to attach under: $root"; exit 2; fi
			parent="$h:$dflt"
			"${TC[@]}" class show dev "$dev" | grep -q "class htb $parent " || { echo "tc[$dev]: refusing, htb default class $parent does not exist: $root"; exit 2; }
			echo "tc[$dev]: existing htb shaper kept; impairing under its default class $parent"
			[[ -z "$("${TC[@]}" filter show dev "$dev" 2>/dev/null)" ]] || echo "tc[$dev]: note: the shaper has its own filters; only traffic that lands in $parent is impaired"
			;;
		*) echo "tc[$dev]: refusing, root qdisc is neither a default one nor an htb with a default class: $root"; exit 2 ;;
	esac
	if [[ $parent == root ]]; then at=(root); else at=(parent "$parent"); fi
	"${TC[@]}" qdisc replace dev "$dev" "${at[@]}" handle $MAJOR: prio bands 3 priomap 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 || exit 3
	# shellcheck disable=SC2086
	"${TC[@]}" qdisc add dev "$dev" parent $MAJOR:3 handle $MINOR: netem $netem || { del_ours; exit 3; }
	# shellcheck disable=SC2086
	"${TC[@]}" qdisc add dev "$dev" parent $MAJOR:2 handle $MINOR_SPORT: netem $netem || { del_ours; exit 3; }
	for spec in "$@"; do
		ip=${spec#ip=}; ip=${ip%%,*}
		port=${spec##*,}
		match="dport" band=3
		[[ $port == sport=* ]] && match="sport" band=2
		port=${port#*=}
		if ! "${TC[@]}" filter add dev "$dev" protocol ip parent $MAJOR: prio 1 u32 \
			match ip protocol ${NC_PROTO:-17} 0xff match ip dst "$ip/32" match ip "$match" "$port" 0xffff flowid $MAJOR:$band; then
			del_ours
			exit 3
		fi
	done
	# The watchdog deletes only a qdisc that is still ours, from wherever it hangs.
	if [[ $parent == root ]]; then wddel="root"; else wddel="parent $parent"; fi
	setsid nohup bash -c "sleep $maxsec; if sudo -n tc qdisc show dev $dev | grep -q 'prio $MAJOR:'; then sudo -n tc qdisc del dev $dev $wddel; fi; rm -f $pidfile" >/dev/null 2>&1 </dev/null &
	echo $! > "$pidfile"
	report
	;;
netem)
	# shellcheck disable=SC2086
	ours && "${TC[@]}" qdisc change dev "$dev" parent $MAJOR:3 handle $MINOR: netem $3
	# shellcheck disable=SC2086
	ours && "${TC[@]}" qdisc change dev "$dev" parent $MAJOR:2 handle $MINOR_SPORT: netem $3
	;;
clear)
	if [[ -f $pidfile ]]; then
		pkill -P "$(cat "$pidfile")" sleep 2>/dev/null
		kill "$(cat "$pidfile")" 2>/dev/null
		rm -f "$pidfile"
	fi
	ours && del_ours
	report
	ours && exit 1
	exit 0
	;;
*) echo "unknown action $action"; exit 64 ;;
esac
