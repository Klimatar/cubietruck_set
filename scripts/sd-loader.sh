#!/bin/bash

clear

exitflag=0

# Function to check and acquire sudo privileges
check_privileges() {
    if [[ $EUID -ne 0 ]]; then
        echo "Administrator privileges required."
        sudo -v >/dev/null 2>&1 || { echo "Failed to acquire sudo privileges."; safe_exit; }
    fi
}

# Function for safe exit
safe_exit() {
    exitflag=1
}

# Check arguments and file existence
[[ $# -ne 1 ]] && echo "Usage: $0 <path_to_list_file>" && safe_exit

list_file="$1"
[[ ! -f "$list_file" ]] && echo "File $list_file not found!" && safe_exit

# System disks detection
get_system_disks() {
    local disks=()
    for mountpoint in / /boot /home; do
        source=$(findmnt -n -o SOURCE $mountpoint 2>/dev/null)
        [[ -n "$source" ]] && disk=$(lsblk -n -o PKNAME "$source" 2>/dev/null | head -1) && \
            disks+=("$disk")
    done
    printf '%s\n' "${disks[@]}" | sort -u
}

system_disks=($(get_system_disks))

# Cursor movement
move_up_and_clear() {
    printf '\033[1A\033[K'%.0s $(seq 1 $1)
}

# Disk list
get_disks() {
    lsblk -d -n -o NAME 2>/dev/null | grep -E '^(sd|mmcblk|nvme)' | sort
}

# Function to run commands with appropriate privileges
run_privileged() {
    if [[ $EUID -eq 0 ]]; then
        "$@"
    else
        sudo "$@"
    fi
}

do_magick() {
    [[ -z "$selected_disk" ]] && echo "No disk selected." && safe_exit

    read -p "All data on $selected_disk will be destroyed! Continue? [y/N]: " confirm
    [[ ! $confirm =~ ^[Yy]$ ]] && echo "Operation canceled." && safe_exit

    # Partition setup
    if [[ $selected_disk =~ nvme ]]; then
        part1="${selected_disk}p1"
        part2="${selected_disk}p2"
    elif [[ $selected_disk =~ mmcblk ]]; then
        part1="${selected_disk}p1"
        part2="${selected_disk}p2"
    else
        part1="${selected_disk}1"
        part2="${selected_disk}2"
    fi

    # Check and acquire sudo privileges early
    check_privileges

# Create partitions
echo "Creating partitions on $selected_disk..."
run_privileged fdisk $selected_disk <<EOF >/dev/null 2>&1
o
n
p
1

+16M
Yes
t
6
n
p
2

+16M
Yes
t
2
6
w
EOF

    [[ $? -ne 0 ]] && echo "Error creating partitions!" && safe_exit

    sync && sleep 1

    # Format partitions
    for part in $part1 $part2; do
        echo "Formatting partition $part..."
        label=$([[ "$part" == "$part1" ]] && echo "UBOOT" || echo "UBOOT_FILES")
        run_privileged mkfs.vfat -F 16 -n $label $part || {
            echo "Error formatting $part!"; safe_exit
        }
    done

    # File processing
    script_name=$(basename "$0")
    [[ "$script_name" == "bash" ]] && script_name=$(basename "${BASH_SOURCE[0]}")
    pattern=$(grep "^${script_name}:" "$list_file" | cut -d: -f2-)

    [[ ${#pattern[@]} -eq 0 ]] && echo "No key '${script_name}' in $list_file!" && safe_exit

    first_pattern=($(eval echo ${pattern[0]}))

    if [[ ${#first_pattern[@]} -eq 0 ]]; then
        echo "No match: ${pattern[0]}" && safe_exit
    fi


    [[ ! -f "${first_pattern[0]}" ]] && echo "File ${first_pattern[0]} not found!" && safe_exit

    # Write image
    echo "Writing image to $selected_disk..."
    run_privileged dd if="${first_pattern[0]}" of=$selected_disk bs=1024 seek=8 conv=fsync status=progress

    echo "Operation completed successfully!"
}

# Initial setup
last_disks=()
selected_disk=""
force_redraw=true
menu_displayed=false
total_menu_lines=0
input_line=1
last_menu_height=0  # To store the height of the previous menu

# Main loop
while true && [[ exitflag -eq 0 ]]; do
    current_disks=($(get_disks))
    disks_changed=false
    [[ "${current_disks[*]}" != "${last_disks[*]}" ]] && disks_changed=true
    
    if [[ "$disks_changed" == true || "$force_redraw" == true || "$menu_displayed" == false ]]; then
        # Clear the previous menu area
        if [[ "$menu_displayed" == true ]]; then
            # Move to the beginning of the menu and clear the required number of lines
            printf "\033[1;0H"
            for ((i=0; i<last_menu_height; i++)); do
                printf "\033[K\n"
            done
            printf "\033[${last_menu_height};0H"
        fi
        
        # Move to the beginning to draw the new menu
        printf "\033[1;0H"
        
        if [[ ${#current_disks[@]} -eq 0 ]]; then
            echo "No suitable devices found."
            echo "Connect a device and wait..."
            total_menu_lines=2
            last_menu_height=3  # 2 message lines + 1 prompt line
        else
            echo "Select disk for writing:"
            # Separate system and non-system disks
            system_list=()
            non_system_list=()
            for disk in "${current_disks[@]}"; do
                is_system=false
                for sys_disk in "${system_disks[@]}"; do
                    [[ "$disk" == "$sys_disk" ]] && is_system=true && break
                done
                if [[ "$is_system" == true ]]; then
                    system_list+=("$disk")
                else
                    non_system_list+=("$disk")
                fi
            done
            
            # Display system disks with s-prefix
            for i in "${!system_list[@]}"; do
                echo "S$((i+1))) ${system_list[i]} (system)"
            done
            
            # Display non-system disks with regular numbering
            for i in "${!non_system_list[@]}"; do
                echo "$((i+1))) ${non_system_list[i]}"
            done
            
            total_menu_lines=$((2 + ${#system_list[@]} + ${#non_system_list[@]}))
            last_menu_height=$((total_menu_lines + 1))  # +1 for exit line
        fi
        
        echo -en "\033[3m 'e' - exit\033[0m"
        
        input_line=$((total_menu_lines + 1))
        printf "\033[${input_line};0H\033[K> "
        
        force_redraw=false
        menu_displayed=true
        last_disks=("${current_disks[@]}")
    fi
    
    if read -t 1 -r choice; then
        # Handle s-prefixed input for system disks
        if [[ "$choice" =~ ^[sS][0-9]+$ ]]; then
            num=${choice:1}  # Remove the 's' prefix
            if [[ $num -ge 1 && $num -le ${#system_list[@]} ]]; then
                selected_disk="/dev/${system_list[num-1]}"
                break
            else
                printf "\033[${input_line};0H\033[K> "
            fi
        # Handle regular numbered input for non-system disks
        elif [[ "$choice" =~ ^[0-9]+$ ]]; then
            if [[ $choice -ge 1 && $choice -le ${#non_system_list[@]} ]]; then
                selected_disk="/dev/${non_system_list[choice-1]}"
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

if [[ exitflag -eq 0 ]]; then
    do_magick
fi

echo "Exiting script..."

(exit $exitflag)
