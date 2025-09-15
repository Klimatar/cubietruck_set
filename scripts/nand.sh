#!/bin/bash

clear

exitflag=0

safe_exit() {
    # Clear input buffer and exit cleanly
    while read -t 0.1 -r; do :; done
    exitflag=1
}

[[ $# -ne 1 ]] && echo "Usage: $0 <path_to_list_file>" && safe_exit

list_file="$1"
[[ ! -f "$list_file" ]] && echo "File $list_file not found!" && safe_exit

check_priv() {
    if [[ $EUID -ne 0 ]]; then
        echo "Administrator privileges required."
        sudo -v || { echo "Failed to acquire sudo privileges."; safe_exit; }
    fi
}

# Request privileges at startup
check_priv

find_uboot() {
    for label in "UBOOT_FILES" "UBOOT" "BOOT_FILES" "LDR_FILES"; do
        part=$(blkid -l -o device -t LABEL="$label" 2>/dev/null | head -1)
        [[ -n "$part" && -b "$part" ]] && echo "$part" && return 0
    done
    return 1
}

get_non_system() {
    lsblk -d -n -o NAME 2>/dev/null | grep -E '^(sd|mmcblk|nvme)' | while read disk; do
        lsblk -r -n -o MOUNTPOINT "/dev/$disk" 2>/dev/null | grep -q -E '^(/|/boot|/home)' || echo "$disk"
    done
}

get_partitions() {
    for disk in $(get_non_system); do
        lsblk -r -n -o NAME "/dev/$disk" 2>/dev/null | grep -E "[0-9]$" | sed 's|^|/dev/|'
    done
}

run_priv() {
    if [[ $EUID -eq 0 ]]; then "$@"; else sudo "$@"; fi
}

do_magick() {
    mnt_point=$(mktemp -d)

    echo "Mounting $selected to $mnt_point..."
    run_priv mount $selected $mnt_point || {
        echo "Failed to mount $selected!"
        rmdir "$mnt_point"
        safe_exit
    }

    script_name=$(basename "$0")
    [[ "$script_name" == "bash" ]] && script_name=$(basename "${BASH_SOURCE[0]}")
    patterns=($(grep "^${script_name}:" "$list_file" | cut -d: -f2-))

    [[ ${#patterns[@]} -eq 0 ]] && echo "No files found for $script_name!" && \
    run_priv umount $mnt_point && rmdir "$mnt_point" && safe_exit

    echo "Copying files to $selected..."
    for pattern in "${patterns[@]}"; do
        for file in $(eval echo $pattern); do
            if [[ -f "$file" ]]; then
                echo "Copying $file..." && run_priv cp "$file" "$mnt_point/"
            else
                echo "No match: $file" && safe_exit
            fi
        done
    done

    echo "Unmounting $selected..."
    run_priv umount $mnt_point || echo "Warning: Failed to unmount cleanly!"
    rmdir "$mnt_point"

    # Clear input buffer before exit
    while read -t 0.1 -r; do :; done
    echo "Operation completed successfully!"
}

# Check for UBOOT_FILES before entering the loop
uboot_part=$(find_uboot)
if [[ -n "$uboot_part" ]]; then
    selected="$uboot_part"
    clear
    echo "Found UBOOT_FILES partition: $selected"
    echo "Using it automatically."
else
    # Variables for dynamic menu
    last_parts=()
    selected=""
    force_redraw=true
    menu_displayed=false
    total_menu_lines=0
    input_line=1
    last_menu_height=0

    # Main loop with dynamic updates
    while true && [[ exitflag -eq 0 ]]; do
        # Get current partition list
        current_parts=($(get_partitions))
        parts_changed=false
        [[ "${current_parts[*]}" != "${last_parts[*]}" ]] && parts_changed=true

        # Check for UBOOT_FILES only if the partition list has changed
        if [[ "$parts_changed" == true ]]; then
            uboot_part=$(find_uboot)
            if [[ -n "$uboot_part" ]]; then
                selected="$uboot_part"
                clear
                echo "Found UBOOT_FILES partition: $selected"
                echo "Using it automatically."
                break
            fi
        fi

        if [[ "$parts_changed" == true || "$force_redraw" == true || "$menu_displayed" == false ]]; then
            # Clear previous menu if it was displayed
            if [[ "$menu_displayed" == true ]]; then
                printf "\033[1;0H"
                for ((i=0; i<last_menu_height; i++)); do
                    printf "\033[K\n"
                done
                printf "\033[${last_menu_height};0H"
            fi

            # Move to top and display new menu
            printf "\033[1;0H"

            if [[ ${#current_parts[@]} -eq 0 ]]; then
                echo "No suitable partitions found."
                echo "Connect a device with UBOOT_FILES partition."
                total_menu_lines=3
                last_menu_height=3  # 2 message lines + 1 prompt line
            else
                echo "Select partition:"
                for i in "${!current_parts[@]}"; do
                    echo "$((i+1))) ${current_parts[i]}"
                done
                total_menu_lines=$((2 + ${#current_parts[@]}))
                last_menu_height=$((total_menu_lines + 1))  # +1 for exit line
            fi

            echo -en "\033[3m 'e' - exit\033[0m"

            input_line=$((total_menu_lines + 1))
            printf "\033[${input_line};0H\033[K> "

            force_redraw=false
            menu_displayed=true
            last_parts=("${current_parts[@]}")
        fi

        # Read input with timeout for dynamic updates
        if read -t 0.5 -r choice; then
            if [[ "$choice" =~ ^[0-9]+$ ]]; then
                if [[ $choice -ge 1 && $choice -le ${#current_parts[@]} ]]; then
                    selected="${current_parts[choice-1]}"
                    break
                else
                    printf "\033[${input_line};0H\033[K> "
                fi
            elif [[ "$choice" =~ ^[eE]($|[xX][iI][tT])$ ]]; then
                safe_exit
            else
                printf "\033[${input_line};0H\033[K> "
            fi
        fi
    done
fi

if [[ exitflag -eq 0 ]]; then
    do_magick
fi

echo "Exiting script..."

(exit $exitflag)
