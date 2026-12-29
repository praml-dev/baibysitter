#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch/bin" "$scratch/state"
export PATH="$scratch/bin:$PATH" B9R_ENGINE=docker B9R_RUNTIME=runc STATE="$scratch/state" CALLS="$scratch/calls"
printf -v WS '%064d' 1
printf -v NET '%064d' 2
printf -v NEW '%064d' 3
printf -v OLD '%064d' 4
printf -v OTHER '%064d' 5
export WS NET NEW OLD OTHER
cat >"$scratch/bin/docker" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$CALLS"
state_file=$STATE/containers
load() { [[ ! -f $state_file ]] || mapfile -t rows <"$state_file"; }
save() { printf '%s\n' "${rows[@]}" >"$state_file"; }
get_field() { awk -F'\t' -v id="$1" -v n="$2" '$1==id || $2==id {print $n; exit}' "$state_file"; }
case "$1" in
    ps)
        load
        filter_name=
        filter_id=
        for arg in "$@"; do
            case $arg in name=*) filter_name=${arg#name=} ;; id=*) filter_id=${arg#id=} ;; esac
        done
        for row in "${rows[@]}"; do
            IFS=$'\t' read -r id name workspace target host port status image protocol managed <<<"$row"
            [[ -n ${id-} ]] || continue
            [[ $* != *'label=dev.baibysitter.forward=true'* || $managed == true ]] || continue
            [[ -z $filter_name || "/$name" =~ $filter_name ]] || continue
            [[ -z $filter_id || $id == "$filter_id" ]] || continue
            if [[ $* == *'{{.Names}}'* || $* == *'{{.State}}'* ]]; then
                printf '%s %s %s %s %s %s %s %s\n' "$id" "$name" "$workspace" "$target" "$host" "$port" "$status" "$protocol"
            elif [[ $* == *'{{.Label'* ]]; then
                printf '%s %s %s %s %s\n' "$id" "$workspace" "$target" "$host" "$port"
            elif [[ $* == *'{{.ID}}'* ]]; then printf '%s\n' "$id"; fi
        done
        ;;
    network)
        [[ $2 == inspect ]] || exit 99
        if [[ ${*: -1} == b9r-internet-bridge ]]; then
            printf '%s local bridge false egress\n' "$NET"
        else
            printf '%s b9r-workspaces local bridge true false workspace true false isolated\n' "$NET"
        fi
        ;;
    pull) [[ ${FAIL_PULL-} != yes ]] ;;
    image) printf 'sha256:%s\n' "$NEW" ;;
    inspect)
        format=
        args=("$@")
        for ((i=0; i<${#args[@]}; i++)); do
            if [[ ${args[$i]} == --format ]]; then format=${args[$((i+1))]}; break; fi
        done
        target=${args[-1]}
        if [[ $format == *'{{.State.Status}}'* && $format == *'dev.baibysitter.forward.target-port'* ]]; then
            id=$target
            IFS=$'\t' read -r _ _ workspace actual_target host port state image protocol managed < <(grep -F "$id" "$state_file")
            if [[ $format != *'{{.Image}}'* ]]; then
                printf '%s true tcp %s %s %s %s\n' "$state" "$workspace" "$actual_target" "$host" "$port"
            else
                printf '%s %s %s true tcp %s %s %s\n' "$image" "$actual_target" "$state" "$workspace" "$host" "$port"
            fi
        elif [[ $format == '{{.Image}}' ]]; then get_field "$target" 8
        elif [[ $format == '{{.State.Status}}' ]]; then get_field "$target" 7
        elif [[ $format == '{{.Name}}' ]]; then printf '/%s\n' "$(get_field "$target" 2)"
        elif [[ $format == *'{{.Id}}'* && $format == *'dev.baibysitter.managed'* ]]; then
            [[ $target == ws ]] || exit 1
            printf '%s runc true\n' "$WS"
        else exit 98
        fi
        ;;
    stop|start)
        load
        id=${*: -1}
        for i in "${!rows[@]}"; do
            IFS=$'\t' read -r cid name workspace target host port state image protocol managed <<<"${rows[$i]}"
            if [[ $cid == "$id" || $name == "$id" ]]; then
                [[ ${FAIL_START-} != yes || $1 != start ]] || exit 32
                if [[ $1 == stop ]]; then state=exited; else state=running; fi
                rows[$i]=$(printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s' "$cid" "$name" "$workspace" "$target" "$host" "$port" "$state" "$image" "$protocol" "$managed")
                save
                printf '%s\n' "$cid"
                exit 0
            fi
        done
        exit 1
        ;;
    rename)
        load
        id=$2 new_name=$3
        for i in "${!rows[@]}"; do
            IFS=$'\t' read -r cid name workspace target host port state image protocol managed <<<"${rows[$i]}"
            if [[ $cid == "$id" ]]; then
                rows[$i]=$(printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s' "$cid" "$new_name" "$workspace" "$target" "$host" "$port" "$state" "$image" "$protocol" "$managed")
                save
                exit 0
            fi
        done
        exit 1
        ;;
    rm)
        load
        id=${*: -1}
        next=()
        for row in "${rows[@]}"; do [[ ${row%%$'\t'*} == "$id" ]] || next+=("$row"); done
        rows=("${next[@]}")
        save
        ;;
    run|create)
        command=$1
        shift
        load
        name= workspace= target= host= port= image= protocol=tcp managed=true
        while (($#)); do
            case $1 in
                --name) name=$2; shift 2 ;;
                --label)
                    case $2 in
                        dev.baibysitter.forward.workspace=*) workspace=${2#*=} ;;
                        dev.baibysitter.forward.target=*) target=${2#*=} ;;
                        dev.baibysitter.forward.port=*) host=${2#*=} ;;
                        dev.baibysitter.forward.target-port=*) port=${2#*=} ;;
                        dev.baibysitter.forward.protocol=tcp) protocol=tcp ;;
                    esac
                    shift 2 ;;
                --publish) shift 2 ;;
                --network|--restart|--sysctl) shift 2 ;;
                --detach) shift ;;
                *) image=$1; shift; break ;;
            esac
        done
        id=$(printf '%064d' "$((RANDOM * 32768 + RANDOM))")
        state=created
        if [[ $command == run ]]; then state=running; fi
        if [[ ${FAIL_RUN_ONCE-} == yes && ! -e $STATE/run-failed && $state == running ]]; then
            state=exited
            touch "$STATE/run-failed"
            failed=yes
        else failed=no; fi
        rows+=("$(printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s' "$id" "$name" "$workspace" "$target" "$host" "$port" "$state" "sha256:$NEW" "$protocol" "$managed")")
        save
        [[ $failed != yes ]] || exit 31
        printf '%s\n' "$id"
        ;;
    *) exit 99 ;;
esac
STUB
chmod +x "$scratch/bin/docker"
set_rows() {
    printf '%s\tws\t\t\t\t\trunning\t\t\ttrue\n' "$WS" >"$STATE/containers"
    printf '%s\tb9r-forward-tcp-8080\tws\t%s\t8080\t8081\trunning\tsha256:%s\ttcp\ttrue\n' \
        "$(printf '%064d' 10)" "$WS" "$OLD" >>"$STATE/containers"
    printf '%s\tb9r-forward-tcp-8082\tws\t%s\t8082\t8083\texited\tsha256:%s\ttcp\ttrue\n' \
        "$(printf '%064d' 11)" "$WS" "$OLD" >>"$STATE/containers"
    if [[ ${OLD_TARGET_LIVE-} == yes ]]; then
        printf '%s\told-target\t\t\t\t\trunning\t\t\tfalse\n' "$OTHER" >>"$STATE/containers"
    fi
}
run() {
    local expected=$1 status=0
    shift
    : >"$CALLS"
    env B9R_ROOT="$root" "$@" "$root/hooks/update/30-forwarding" >"$scratch/out" 2>"$scratch/err" || status=$?
    if [[ $status != "$expected" ]]; then
        printf 'Expected status %s, got %s\nstdout:\n' "$expected" "$status" >&2
        cat "$scratch/out" "$scratch/err" >&2
        return 1
    fi
}
set_rows
run 0
source "$root/lib/defaults.sh"
grep -Fxq "pull $B9R_DEFAULT_FORWARD_IMAGE" "$CALLS"
! grep -Fq 'b9r-forward-staged' "$STATE/containers"
awk -F'\t' -v ws="$WS" -v new="sha256:$NEW" '$2=="b9r-forward-tcp-8080" {exit !($4==ws && $7=="running" && $8==new)}' "$STATE/containers"
awk -F'\t' -v ws="$WS" -v new="sha256:$NEW" '$2=="b9r-forward-tcp-8082" {exit !($4==ws && ($7=="exited" || $7=="created") && $8==new)}' "$STATE/containers"

# A failed run leaves a stopped replacement and a staged running rule; a fresh hook process repairs it.
set_rows
run 1 FAIL_RUN_ONCE=yes
grep -Fq 'b9r-forward-staged-tcp-8080-running' "$STATE/containers"
run 0
grep -Fq 'start ' "$CALLS"
! grep -Fq 'b9r-forward-staged' "$STATE/containers"
awk -F'\t' -v new="sha256:$NEW" '$2=="b9r-forward-tcp-8080" {exit !($7=="running" && $8==new)}' "$STATE/containers"

# Pull failure and a still-live mismatched target never remove or retarget relays.
set_rows
run 1 FAIL_PULL=yes
! grep -Fq 'rename ' "$CALLS"
OLD_TARGET=$(printf '%064d' 9)
set_rows
# A mismatched live ID is conservatively reported, leaving its relay unchanged.
sed -i "s/$WS\t8080\t8081/$OLD_TARGET\t8080\t8081/" "$STATE/containers"
printf '%s\told-target\t\t\t\t\trunning\t\t\tfalse\n' "$OLD_TARGET" >>"$STATE/containers"
run 1 OLD_TARGET_LIVE=yes
grep -Fq 'targets a different workspace' "$scratch/err"

# A missing old ID may be retargeted to the newly recreated managed workspace.
set_rows
sed -i "s/$WS\t8080\t8081/$OTHER\t8080\t8081/" "$STATE/containers"
run 0
awk -F'\t' -v ws="$WS" -v new="sha256:$NEW" '$2=="b9r-forward-tcp-8080" {exit !($4==ws && $7=="running" && $8==new)}' "$STATE/containers"

run 0 B9R_ENGINE=podman
test ! -s "$CALLS"
echo 'Socat update recovers staged relay replacements and preserves rule states.'
