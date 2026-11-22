set -euo pipefail

check_privileges() {
    if [ "$(id -u)" -ne 0 ]; then
        printf "\033[38;5;196mError: Script must be run as root (sudo).\033[0m\n" >&2
        exit 1
    fi
}

get_mem_kb() {
    local key="$1"
    local val

    val=$(awk -v target="$key:" '$1 == target { print $2 }' /proc/meminfo)

    if [ -z "$val" ]; then
        echo "0"
    else
        echo "$val"
    fi
}

get_total_process_cpu() {
    ps -eo pcpu= | awk '{ sum += $1 } END { printf "%.1f%%", sum }'
}

get_running_tasks() {
    awk '{ print $4 }' /proc/loadavg
}

get_cpu_load() {
    awk '{ printf "%s, %s, %s", $1, $2, $3 }' /proc/loadavg
}

get_protected_pids() {
    local pids
    local session_id
    local ssh_pids
    local system_pids

    pids=" 1 2 $$ $PPID "

    session_id=$(ps -o sess= -p "$$" 2>/dev/null | tr -d ' ' || true)

    if [ -n "$session_id" ]; then
        pids="$pids $session_id "
    fi

    ssh_pids=$(pgrep -d ' ' sshd 2>/dev/null || true)
    pids="$pids $ssh_pids "

    system_pids=$(ps -eo pid=,comm= | awk '
    $2 ~ /^(systemd.*|init|sshd|ssh|bash|sh|zsh|login|su|sudo|journald|udevd|dbus.*|containerd.*|dockerd.*)$/ {
        print $1
    }' | tr '\n' ' ')

    pids="$pids $system_pids "

    echo "$pids"
}

get_target_processes() {
    local protected="$1"

    ps -eo pid=,pcpu=,pmem=,comm= --sort=-pcpu | awk -v prot=" $protected " '
    {
        pid = $1 + 0
        cpu = $2 + 0
        mem = $3 + 0
        comm = $4

        if (pid <= 2) {
            next
        }

        if (index(prot, " " pid " ") > 0) {
            next
        }

        if (cpu >= 2.0 || mem >= 2.0) {
            printf "%d %s %.1f %.1f\n", pid, comm, cpu, mem
        }
    }'
}

clean_caches() {
    sync

    (echo 3 > /proc/sys/vm/drop_caches) 2>/dev/null || true

    if [ -f /proc/sys/vm/compact_memory ]; then
        (echo 1 > /proc/sys/vm/compact_memory) 2>/dev/null || true
    fi
}

terminate_heavy_processes() {
    local protected
    local targets
    local killed_count
    local pid
    local comm
    local cpu
    local mem

    protected=$(get_protected_pids)
    targets=$(get_target_processes "$protected")
    killed_count=0

    if [ -n "$targets" ]; then
        printf "\033[1;38;5;220mScanning & terminating high resource processes:\033[0m\n"

        while read -r pid comm cpu mem; do
            [ -z "$pid" ] && continue

            printf "  \033[1;38;5;196m[TERMINATE]\033[0m \033[38;5;245mPID\033[0m \033[1;38;5;220m%-7s\033[0m \033[38;5;75m%-18s\033[0m \033[38;5;245mCPU:\033[0m \033[1;38;5;208m%5s%%\033[0m  \033[38;5;245mRAM:\033[0m \033[1;38;5;141m%5s%%\033[0m\n" \
                "$pid" "($comm)" "$cpu" "$mem"

            kill -15 "$pid" 2>/dev/null || true
            killed_count=$((killed_count + 1))
        done <<< "$targets"

        sleep 1

        while read -r pid comm cpu mem; do
            [ -z "$pid" ] && continue

            if kill -0 "$pid" 2>/dev/null; then
                kill -9 "$pid" 2>/dev/null || true
            fi
        done <<< "$targets"

        sleep 1
        printf "\033[1;38;5;46mSuccessfully stopped %d processes.\033[0m\n\n" "$killed_count"
    else
        printf "\033[38;5;49mNo rogue processes found exceeding threshold.\033[0m\n\n"
    fi
}

pad_right() {
    local str="$1"
    local width="$2"
    local len="${#str}"

    if [ "$len" -ge "$width" ]; then
        printf "%.*s" "$width" "$str"
    else
        printf "%s%*s" "$str" "$((width - len))" ""
    fi
}

pad_center() {
    local str="$1"
    local width="$2"
    local len="${#str}"
    local left_pad
    local right_pad

    if [ "$len" -ge "$width" ]; then
        printf "%.*s" "$width" "$str"
        return
    fi

    left_pad=$(((width - len) / 2))
    right_pad=$((width - len - left_pad))

    printf "%*s%s%*s" "$left_pad" "" "$str" "$right_pad" ""
}

print_row() {
    local metric="$1"
    local before="$2"
    local after="$3"
    local metric_color="$4"
    local before_color="$5"
    local after_color="$6"

    printf "\033[38;5;51m│\033[0m %b%s\033[0m \033[38;5;51m│\033[0m %b%s\033[0m \033[38;5;51m│\033[0m %b%s\033[0m \033[38;5;51m│\033[0m\n" \
        "$metric_color" "$(pad_right "$metric" 26)" \
        "$before_color" "$(pad_center "$before" 20)" \
        "$after_color" "$(pad_center "$after" 20)"
}

main() {
    local total_ram
    local free_ram_before
    local avail_ram_before
    local cached_ram_before
    local total_cpu_before
    local tasks_before
    local cpu_load_before

    local free_ram_after
    local avail_ram_after
    local cached_ram_after
    local total_cpu_after
    local tasks_after
    local cpu_load_after

    check_privileges

    clear

    total_ram=$(get_mem_kb "MemTotal")
    free_ram_before=$(get_mem_kb "MemFree")
    cached_ram_before=$(( $(get_mem_kb "Cached") + $(get_mem_kb "Buffers") ))
    avail_ram_before=$(get_mem_kb "MemAvailable")

    if [ "$avail_ram_before" -le 0 ]; then
        avail_ram_before=$(( free_ram_before + cached_ram_before ))
    fi

    total_cpu_before=$(get_total_process_cpu)
    tasks_before=$(get_running_tasks)
    cpu_load_before=$(get_cpu_load)

    terminate_heavy_processes
    clean_caches

    free_ram_after=$(get_mem_kb "MemFree")
    cached_ram_after=$(( $(get_mem_kb "Cached") + $(get_mem_kb "Buffers") ))
    avail_ram_after=$(get_mem_kb "MemAvailable")

    if [ "$avail_ram_after" -le 0 ]; then
        avail_ram_after=$(( free_ram_after + cached_ram_after ))
    fi

    total_cpu_after=$(get_total_process_cpu)
    tasks_after=$(get_running_tasks)
    cpu_load_after=$(get_cpu_load)

    printf "\033[38;5;51m┌────────────────────────────┬──────────────────────┬──────────────────────┐\033[0m\n"
    printf "\033[38;5;51m│\033[1;38;5;255m %s \033[0m\033[38;5;51m│\033[1;38;5;203m %s \033[0m\033[38;5;51m│\033[1;38;5;46m %s \033[0m\033[38;5;51m│\033[0m\n" \
        "$(pad_center "System Metric" 26)" \
        "$(pad_center "Before Cleanup" 20)" \
        "$(pad_center "After Cleanup" 20)"
    printf "\033[38;5;51m├────────────────────────────┼──────────────────────┼──────────────────────┤\033[0m\n"

    print_row "Used RAM" \
        "$(( (total_ram - avail_ram_before) / 1024 )) MB" \
        "$(( (total_ram - avail_ram_after) / 1024 )) MB" \
        "\033[38;5;75m" \
        "\033[1;38;5;203m" \
        "\033[1;38;5;46m"

    print_row "Free RAM" \
        "$(( free_ram_before / 1024 )) MB" \
        "$(( free_ram_after / 1024 )) MB" \
        "\033[38;5;75m" \
        "\033[38;5;209m" \
        "\033[1;38;5;46m"

    print_row "Buffer & Cache" \
        "$(( cached_ram_before / 1024 )) MB" \
        "$(( cached_ram_after / 1024 )) MB" \
        "\033[38;5;141m" \
        "\033[38;5;215m" \
        "\033[38;5;158m"

    print_row "Total Process CPU" \
        "$total_cpu_before" \
        "$total_cpu_after" \
        "\033[38;5;215m" \
        "\033[1;38;5;196m" \
        "\033[1;38;5;46m"

    print_row "Runnable Tasks" \
        "$tasks_before" \
        "$tasks_after" \
        "\033[38;5;222m" \
        "\033[1;38;5;208m" \
        "\033[1;38;5;49m"

    print_row "CPU Load (1m, 5m, 15m)" \
        "$cpu_load_before" \
        "$cpu_load_after" \
        "\033[38;5;186m" \
        "\033[38;5;203m" \
        "\033[38;5;120m"

    printf "\033[38;5;51m└────────────────────────────┴──────────────────────┴──────────────────────┘\033[0m\n"
}

main
