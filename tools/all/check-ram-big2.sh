#!/usr/bin/env bash
export LC_NUMERIC=C

LIMIT=15
MODE="group"
FILTER=""
WATCH=""
SORT_BY="pss"

show_help() {
    cat << 'EOF'
Penggunaan: check-ram-big1.sh [JUMLAH] [OPSI]

Opsi:
  -n, --limit <N>       Tampilkan N baris teratas (default: 15)
  -p, --pid             Mode detail per-PID (melacak tab/proses spesifik)
  -f, --filter <KATA>   Filter berdasarkan nama aplikasi atau argumen proses
  -s, --sort <KOLOM>    Urutkan berdasarkan: pss (default), uss, rss, gpu, procs
  -g, --gpu             Pintasan untuk mengurutkan berdasarkan GPU RAM (--sort gpu)
  -w, --watch [DETIK]   Auto-refresh secara berkala (default: 2 detik)
  -h, --help            Tampilkan bantuan ini

Contoh:
  ./check-ram-big1.sh              # Top 15 aplikasi berdasarkan Real RAM (PSS)
  ./check-ram-big1.sh -g           # Urutkan aplikasi pemakan GPU RAM terbesar
  ./check-ram-big1.sh -p -f chrome # Detail RAM & GPU RAM tiap proses/tab Chrome
  ./check-ram-big1.sh -w 2         # Pantau live setiap 2 detik
  sudo ./check-ram-big1.sh         # Sertakan proses root & total GEM kernel
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -n|--limit)
            if [[ -n "$2" && "$2" =~ ^[0-9]+$ ]]; then
                LIMIT="$2"
                shift 2
            else
                echo "Error: --limit membutuhkan angka bulat."
                exit 1
            fi
            ;;
        -p|--pid)
            MODE="pid"
            shift
            ;;
        -f|--filter)
            FILTER="$2"
            shift 2
            ;;
        -s|--sort)
            SORT_BY=$(echo "$2" | tr '[:upper:]' '[:lower:]')
            [[ "$SORT_BY" == "vram" ]] && SORT_BY="gpu"
            shift 2
            ;;
        -g|--gpu)
            SORT_BY="gpu"
            shift
            ;;
        -w|--watch)
            if [[ -n "$2" && "$2" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
                WATCH="$2"
                shift 2
            else
                WATCH=2
                shift
            fi
            ;;
        -h|--help)
            show_help
            exit 0
            ;;
        *)
            if [[ "$1" =~ ^[0-9]+$ ]]; then
                LIMIT="$1"
                shift
            else
                echo "Opsi tidak dikenal: $1 (gunakan -h untuk bantuan)"
                exit 1
            fi
            ;;
    esac
done

if ! command -v smem &> /dev/null; then
    echo "Error: 'smem' belum terpasang. Install terlebih dahulu lewat package manager."
    exit 1
fi

if [[ -t 1 ]]; then
    C_RESET=$'\033[0m'
    C_BOLD=$'\033[1m'
    C_DIM=$'\033[2m'
    C_RED=$'\033[31m'
    C_GREEN=$'\033[32m'
    C_YELLOW=$'\033[33m'
    C_MAGENTA=$'\033[35m'
    C_CYAN=$'\033[36m'
else
    C_RESET=""; C_BOLD=""; C_DIM=""; C_RED=""; C_GREEN=""; C_YELLOW=""; C_MAGENTA=""; C_CYAN=""
fi

collect_telemetry() (
    shopt -s nullglob

    # 1. Info Perangkat Keras GPU (NVIDIA, AMD, Intel)
    if command -v nvidia-smi &> /dev/null; then
        nvidia-smi --query-gpu=name,memory.used,memory.total,utilization.gpu,temperature.gpu \
            --format=csv,noheader,nounits 2>/dev/null | \
            awk -F', ' '{printf "GPU_HW|%s|%.0f|%.0f|%s|%s|-|VRAM\n", $1, $2, $3, $4, $5}'

        nvidia-smi pmon -c 1 -s m 2>/dev/null | awk '
            !/^#/ && $2 ~ /^[0-9]+$/ && $4 ~ /^[0-9]+$/ { vram[$2] += $4 }
            END { for (p in vram) printf "GPU_FDINFO|%s|%.2f\n", p, vram[p] }'
    fi

    for card in /sys/class/drm/card[0-9]; do
        [[ -d "$card/device" ]] || continue
        drv=$(basename "$(readlink -f "$card/device/driver" 2>/dev/null)" 2>/dev/null)
        [[ "$drv" == "nvidia" ]] && continue

        slot=$(basename "$(readlink -f "$card/device" 2>/dev/null)" 2>/dev/null)
        gname=""
        if command -v lspci &> /dev/null && [[ -n "$slot" ]]; then
            gname=$(lspci -s "$slot" 2>/dev/null | sed -E 's/^[^ ]+ [^:]+: //; s/ \(rev [^)]+\)$//')
        fi
        [[ -z "$gname" ]] && gname="GPU (${drv:-integrated})"

        busy="-"
        [[ -r "$card/device/gpu_busy_percent" ]] && busy=$(<"$card/device/gpu_busy_percent")

        temp="-"
        for tfile in "$card"/device/hwmon/hwmon*/temp1_input; do
            if [[ -r "$tfile" ]]; then
                tval=$(<"$tfile")
                temp=$((tval / 1000))
                break
            fi
        done

        freq="-"
        if [[ -r "$card/gt_cur_freq_mhz" && -r "$card/gt_max_freq_mhz" ]]; then
            freq="$(<"$card/gt_cur_freq_mhz")/$(<"$card/gt_max_freq_mhz") MHz"
        elif [[ -r "$card/gt/gt0/rps_cur_freq_mhz" && -r "$card/gt/gt0/rps_max_freq_mhz" ]]; then
            freq="$(<"$card/gt/gt0/rps_cur_freq_mhz")/$(<"$card/gt/gt0/rps_max_freq_mhz") MHz"
        fi

        if [[ -r "$card/device/mem_info_vram_total" && -r "$card/device/mem_info_vram_used" ]]; then
            v_tot=$(($(<"$card/device/mem_info_vram_total") / 1048576))
            v_usd=$(($(<"$card/device/mem_info_vram_used") / 1048576))
            if [[ "$v_tot" -gt 0 ]]; then
                printf "GPU_HW|%s|%s|%s|%s|%s|%s|VRAM\n" "$gname" "$v_usd" "$v_tot" "$busy" "$temp" "$freq"
                if [[ -r "$card/device/mem_info_gtt_total" && -r "$card/device/mem_info_gtt_used" ]]; then
                    g_tot=$(($(<"$card/device/mem_info_gtt_total") / 1048576))
                    g_usd=$(($(<"$card/device/mem_info_gtt_used") / 1048576))
                    printf "GPU_HW|%s (GTT Shared)|%s|%s|-|-|-|GTT\n" "$gname" "$g_usd" "$g_tot"
                fi
                continue
            fi
        fi

        printf "GPU_HW|%s|0|0|%s|%s|%s|SHARED\n" "$gname" "$busy" "$temp" "$freq"
    done

    # 2A. GPU RAM per-PID via DRM fdinfo (AMAN: hanya baca fd yang menunjuk ke /dev/dri/)
    for fd_link in /proc/[0-9]*/fd/*; do
        target=$(readlink "$fd_link" 2>/dev/null) || continue
        [[ "$target" == /dev/dri/* ]] || continue

        pid="${fd_link#/proc/}"
        pid="${pid%%/*}"
        fd="${fd_link##*/}"
        fdinfo="/proc/$pid/fdinfo/$fd"
        [[ -r "$fdinfo" ]] && grep -H -E "^drm-(client-id|(resident|memory|total)-(vram|gtt|system|stolen-system|local)[0-9]*):" "$fdinfo" 2>/dev/null
    done | \
    awk -F'[:/]' '
    function to_mib(str,    num, unit) {
        gsub(/^[ \t]+|[ \t]+$/, "", str)
        num = str + 0
        unit = str
        gsub(/^[0-9.]+[ \t]*/, "", unit)
        if (unit ~ /^Gi?B?$/) return num * 1024
        if (unit ~ /^Mi?B?$/) return num
        if (unit ~ /^Ki?B?$/) return num / 1024
        return num / 1048576
    }
    {
        pid = $3; fd = $5; key = $6; val = $7
        pf = pid SUBSEP fd
        has_pf[pf] = 1; pf_pid[pf] = pid

        if (key == "drm-client-id") {
            gsub(/^[ \t]+|[ \t]+$/, "", val)
            pf_cid[pf] = val
        } else {
            mib = to_mib(val)
            if (key ~ /^drm-resident-(vram|local)[0-9]*$/)                    pf_res_vram[pf] += mib
            else if (key ~ /^drm-resident-(system|stolen-system|gtt)[0-9]*$/) pf_res_sys[pf]  += mib
            else if (key ~ /^drm-memory-(vram|local)[0-9]*$/)                  pf_mem_vram[pf] += mib
            else if (key ~ /^drm-memory-(system|stolen-system|gtt)[0-9]*$/)   pf_mem_sys[pf]  += mib
            else if (key ~ /^drm-total-(vram|local)[0-9]*$/)                   pf_tot_vram[pf] += mib
            else if (key ~ /^drm-total-(system|stolen-system|gtt)[0-9]*$/)    pf_tot_sys[pf]  += mib
        }
    }
    END {
        for (pf in has_pf) {
            pid = pf_pid[pf]
            cid = (pf_cid[pf] != "") ? pf_cid[pf] : ("fd_" pf)
            pc = pid SUBSEP cid
            if (pc in seen_pc) continue
            seen_pc[pc] = 1

            vram = (pf_res_vram[pf] > 0) ? pf_res_vram[pf] : ((pf_mem_vram[pf] > 0) ? pf_mem_vram[pf] : pf_tot_vram[pf])
            sys  = (pf_res_sys[pf]  > 0) ? pf_res_sys[pf]  : ((pf_mem_sys[pf]  > 0) ? pf_mem_sys[pf]  : pf_tot_sys[pf])

            pid_vram[pid] += vram
            pid_sys[pid]  += sys
            all_pids[pid] = 1
        }
        for (p in all_pids) {
            mem = (pid_vram[p] > 0) ? pid_vram[p] : pid_sys[p]
            if (mem > 0) printf "GPU_FDINFO|%s|%.2f\n", p, mem
        }
    }'

    # 2B. Total GEM Objects Intel dari debugfs (aktif otomatis jika pakai sudo, baca baris 1 saja)
    seen_gem=""
    for gem in /sys/kernel/debug/dri/*/i915_gem_objects; do
        if [[ -r "$gem" ]]; then
            real_gem=$(readlink -f "$gem")
            [[ "$seen_gem" == *"|$real_gem|"* ]] && continue
            seen_gem="${seen_gem}|${real_gem}|"
            awk '
            NR == 1 {
                if (match($0, /[0-9]+ bytes/)) {
                    bytes = substr($0, RSTART, RLENGTH - 6) + 0
                    if (bytes > 0) printf "GPU_GEM_TOT|%.2f\n", bytes / 1048576
                }
                exit
            }' "$real_gem" 2>/dev/null
        fi
    done

    # 3. Info ZRAM (jika aktif)
    for zdev in /sys/block/zram*; do
        if [[ -r "$zdev/mm_stat" ]]; then
            awk '{
                if ($1 > 0) printf "ZRAM|%.1f|%.1f|%.1f\n", $1/1048576, $2/1048576, $3/1048576
            }' "$zdev/mm_stat"
        fi
    done

    # 4. Tekanan Memori Kernel (PSI)
    if [[ -r /proc/pressure/memory ]]; then
        awk '/^some/ {
            gsub(/avg10=|avg60=/, "")
            printf "PSI|%s|%s\n", $2, $3
        }' /proc/pressure/memory
    fi

    # 5. Data Proses RAM dari smem
    smem -c "pid pss uss rss command" 2>/dev/null | awk 'NR > 1 {print "SMEM|" $0}'
)

render_report() {
    collect_telemetry | awk \
        -v limit="$LIMIT" \
        -v mode="$MODE" \
        -v filter="$FILTER" \
        -v sort_by="$SORT_BY" \
        -v c_reset="$C_RESET" \
        -v c_bold="$C_BOLD" \
        -v c_dim="$C_DIM" \
        -v c_red="$C_RED" \
        -v c_green="$C_GREEN" \
        -v c_yellow="$C_YELLOW" \
        -v c_magenta="$C_MAGENTA" \
        -v c_cyan="$C_CYAN" '
    BEGIN {
        while ((getline line < "/proc/meminfo") > 0) {
            split(line, parts, ":")
            key = parts[1]
            gsub(/^[ \t]+| kB$/, "", parts[2])
            mem[key] = parts[2] / 1024
        }
        close("/proc/meminfo")
        mem_total = (mem["MemTotal"] > 0) ? mem["MemTotal"] : 1
    }
    /^GPU_HW\|/ {
        split($0, f, "|")
        gpu_count++
        g_name[gpu_count] = f[2]
        g_used[gpu_count] = f[3] + 0
        g_tot[gpu_count]  = f[4] + 0
        g_busy[gpu_count] = f[5]
        g_temp[gpu_count] = f[6]
        g_freq[gpu_count] = f[7]
        g_type[gpu_count] = f[8]
        next
    }
    /^GPU_FDINFO\|/ {
        split($0, f, "|")
        fdinfo_gpu[f[2]] += f[3] + 0
        next
    }
    /^GPU_GEM_TOT\|/ {
        split($0, f, "|")
        gem_total += f[2] + 0
        next
    }
    /^ZRAM\|/ {
        split($0, f, "|")
        zram_orig  += f[2] + 0
        zram_compr += f[3] + 0
        zram_used  += f[4] + 0
        next
    }
    /^PSI\|/ {
        split($0, f, "|")
        psi_10 = f[2] + 0
        psi_60 = f[3] + 0
        has_psi = 1
        next
    }
    /^SMEM\|/ {
        line = substr($0, 6)
        sub(/^[ \t]+/, "", line)
        split(line, cols, /[ \t]+/)

        pid = cols[1]
        pss = cols[2] / 1024
        uss = cols[3] / 1024
        rss = cols[4] / 1024
        gpu = fdinfo_gpu[pid] + 0

        bin = cols[5]
        sub(".*/", "", bin)
        sub(/:$/, "", bin)
        if (bin == "") bin = "unknown"

        cmd_full = ""
        for (i = 5; i <= length(cols); i++) {
            cmd_full = (i == 5 ? cols[i] : cmd_full " " cols[i])
        }

        if (filter != "" && tolower(bin) !~ tolower(filter) && tolower(cmd_full) !~ tolower(filter)) {
            next
        }

        if (mode == "pid") {
            n++
            p_pid[n] = pid
            p_bin[n] = bin
            p_uss[n] = uss
            p_pss[n] = pss
            p_rss[n] = rss
            p_gpu[n] = gpu
            p_cmd[n] = cmd_full
        } else {
            count[bin]++
            total_uss[bin] += uss
            total_pss[bin] += pss
            total_rss[bin] += rss
            total_gpu[bin] += gpu
        }

        sum_procs++
        sum_uss += uss
        sum_pss += pss
        sum_rss += rss
        sum_gpu += gpu
    }
    END {
        if (sum_procs == 0) {
            print "Tidak ada proses yang cocok dengan filter."
            exit
        }

        if (mode == "pid") {
            printf "%s%-7s %-19s %10s %10s %10s %10s  %s%s\n", c_bold, "PID", "APLIKASI", "USS", "PSS (REAL)", "RSS", "GPU MEM", "ARGUMEN", c_reset
            printf "%s-------------------------------------------------------------------------------------------------%s\n", c_dim, c_reset

            for (i = 1; i <= n; i++) {
                for (j = i + 1; j <= n; j++) {
                    v_i = (sort_by == "uss") ? p_uss[i] : ((sort_by == "rss") ? p_rss[i] : ((sort_by == "gpu") ? p_gpu[i] : p_pss[i]))
                    v_j = (sort_by == "uss") ? p_uss[j] : ((sort_by == "rss") ? p_rss[j] : ((sort_by == "gpu") ? p_gpu[j] : p_pss[j]))
                    if (v_j > v_i) {
                        t=p_pid[i]; p_pid[i]=p_pid[j]; p_pid[j]=t
                        t=p_bin[i]; p_bin[i]=p_bin[j]; p_bin[j]=t
                        t=p_uss[i]; p_uss[i]=p_uss[j]; p_uss[j]=t
                        t=p_pss[i]; p_pss[i]=p_pss[j]; p_pss[j]=t
                        t=p_rss[i]; p_rss[i]=p_rss[j]; p_rss[j]=t
                        t=p_gpu[i]; p_gpu[i]=p_gpu[j]; p_gpu[j]=t
                        t=p_cmd[i]; p_cmd[i]=p_cmd[j]; p_cmd[j]=t
                    }
                }
            }

            max_rows = (n < limit) ? n : limit
            for (i = 1; i <= max_rows; i++) {
                col = (p_pss[i] >= 500) ? c_red : ((p_pss[i] >= 150) ? c_yellow : "")
                gpu_str = (p_gpu[i] > 0) ? sprintf("%7.1f MB", p_gpu[i]) : sprintf("%10s", "-")
                arg = p_cmd[i]
                if (length(arg) > 30) arg = substr(arg, 1, 27) "..."
                printf "%s%-7s %-19s %7.1f MB %7.1f MB %7.1f MB %s  %s%s\n", col, p_pid[i], p_bin[i], p_uss[i], p_pss[i], p_rss[i], gpu_str, arg, c_reset
            }
            printf "%s-------------------------------------------------------------------------------------------------%s\n", c_dim, c_reset
            printf "%sTOTAL (%d proses)%-10s %7.1f MB %7.1f MB %7.1f MB %7.1f MB%s\n", c_bold, sum_procs, "", sum_uss, sum_pss, sum_rss, sum_gpu, c_reset
        } else {
            printf "%s%-22s %5s %11s %11s %11s %10s %7s%s\n", c_bold, "APLIKASI", "PROCS", "USS (UNIK)", "PSS (REAL)", "RSS", "GPU MEM", "% RAM", c_reset
            printf "%s-----------------------------------------------------------------------------------%s\n", c_dim, c_reset

            n = 0
            for (app in total_pss) keys[++n] = app

            for (i = 1; i <= n; i++) {
                for (j = i + 1; j <= n; j++) {
                    a_i = keys[i]; a_j = keys[j]
                    v_i = (sort_by == "uss") ? total_uss[a_i] : ((sort_by == "rss") ? total_rss[a_i] : ((sort_by == "gpu") ? total_gpu[a_i] : ((sort_by == "procs") ? count[a_i] : total_pss[a_i])))
                    v_j = (sort_by == "uss") ? total_uss[a_j] : ((sort_by == "rss") ? total_rss[a_j] : ((sort_by == "gpu") ? total_gpu[a_j] : ((sort_by == "procs") ? count[a_j] : total_pss[a_j])))
                    if (v_j > v_i) {
                        tmp = keys[i]; keys[i] = keys[j]; keys[j] = tmp
                    }
                }
            }

            max_rows = (n < limit) ? n : limit
            for (i = 1; i <= max_rows; i++) {
                app = keys[i]
                pss_v = total_pss[app]
                gpu_v = total_gpu[app]
                pct = (pss_v / mem_total) * 100
                col = (pss_v >= 500) ? c_red : ((pss_v >= 150) ? c_yellow : "")
                gpu_str = (gpu_v > 0) ? sprintf("%7.1f MB", gpu_v) : sprintf("%10s", "-")
                printf "%s%-22s %5d %8.1f MB %8.1f MB %8.1f MB %s %6.1f%%%s\n", col, app, count[app], total_uss[app], pss_v, total_rss[app], gpu_str, pct, c_reset
            }

            tot_pct = (sum_pss / mem_total) * 100
            printf "%s-----------------------------------------------------------------------------------%s\n", c_dim, c_reset
            printf "%s%-22s %5d %8.1f MB %8.1f MB %8.1f MB %7.1f MB %6.1f%%%s\n", c_bold, "TOTAL TERPANTAU", sum_procs, sum_uss, sum_pss, sum_rss, sum_gpu, tot_pct, c_reset
        }

        mem_used     = mem_total - mem["MemAvailable"]
        mem_used_pct = (mem_used / mem_total) * 100
        page_cache   = mem["Cached"] + mem["Buffers"] - mem["Shmem"]
        if (page_cache < 0) page_cache = 0
        kernel_mem   = mem["Slab"] + mem["PageTables"] + mem["KernelStack"]

        swap_total = mem["SwapTotal"]
        swap_used  = swap_total - mem["SwapFree"]
        swap_pct   = (swap_total > 0) ? (swap_used / swap_total) * 100 : 0

        printf "%s-----------------------------------------------------------------------------------%s\n", c_dim, c_reset
        printf "%sSISTEM RAM   :%s Terpakai %.1f / %.1f MB (%.1f%%) | Tersedia: %.1f MB\n", c_cyan, c_reset, mem_used, mem_total, mem_used_pct, mem["MemAvailable"]
        printf "%sCACHE/KERNEL :%s Page Cache: %.1f MB | Kernel/Slab: %.1f MB | Shared/tmpfs: %.1f MB\n", c_cyan, c_reset, page_cache, kernel_mem, mem["Shmem"]

        if (zram_orig > 0) {
            ratio = (zram_compr > 0) ? (zram_orig / zram_compr) : 1
            printf "%sSWAP & ZRAM  :%s Swap %.1f / %.1f MB (%.1f%%) | ZRAM: %.1f MB -> %.1f MB (rasio %.1fx)\n", c_cyan, c_reset, swap_used, swap_total, swap_pct, zram_orig, zram_used, ratio
        } else {
            printf "%sSWAP         :%s Terpakai %.1f / %.1f MB (%.1f%%)\n", c_cyan, c_reset, swap_used, swap_total, swap_pct
        }

        if (has_psi) {
            psi_col = (psi_10 >= 10) ? c_red : ((psi_10 >= 1) ? c_yellow : c_green)
            psi_lbl = (psi_10 >= 10) ? "Tinggi (Lag)" : ((psi_10 >= 1) ? "Sedang" : "Normal")
            printf "%sMEM PRESSURE :%s %s%s%s (stall avg10: %.2f%%, avg60: %.2f%%)\n", c_cyan, c_reset, psi_col, psi_lbl, c_reset, psi_10, psi_60
        }

        for (i = 1; i <= gpu_count; i++) {
            extra = ""
            if (g_freq[i] != "-") extra = extra sprintf(" | Clock: %s", g_freq[i])
            if (g_busy[i] != "-") extra = extra sprintf(" | Load: %s%%", g_busy[i])
            if (g_temp[i] != "-") extra = extra sprintf(" | Suhu: %s°C", g_temp[i])

            if (g_tot[i] > 0) {
                gpct = (g_used[i] / g_tot[i]) * 100
                printf "%sGPU %d        :%s %s — %s: %.0f / %.0f MB (%.1f%%)%s\n", c_magenta, i, c_reset, g_name[i], g_type[i], g_used[i], g_tot[i], gpct, extra
            } else {
                gem_str = (gem_total > 0) ? sprintf(" | Total GEM Kernel: %.1f MB", gem_total) : ""
                printf "%sGPU %d        :%s %s — Shared RAM Proses: %.1f MB%s%s\n", c_magenta, i, c_reset, g_name[i], sum_gpu, gem_str, extra
            }
        }
    }'
}

if [[ -n "$WATCH" ]]; then
    while true; do
        output=$(render_report)
        clear
        printf "%sRefresh setiap %ss | Sort: %s | %s | Ctrl+C untuk keluar%s\n\n" "$C_DIM" "$WATCH" "$SORT_BY" "$(date '+%H:%M:%S')" "$C_RESET"
        printf "%s\n" "$output"
        sleep "$WATCH"
    done
else
    render_report
fi
