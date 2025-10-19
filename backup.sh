#!/bin/bash

# Automated Backup Script
# Author: Sami Hajji
# Description: Creates compressed backups and rotates old ones


set -euo pipefail
# set -e : exit immediately if a command returns non-zero (prevent the script from
#	   continuing to run on partial failures.
# set -u : treat unset variables as errors, thus preventing subtle bugs.
# set -o pipefail: if any command in a pipeline fails, the pipeline would return a
#                  failure code.


# ===== Configuration ======
SOURCE_DIRS=("/etc" "/var/log" "/home")
PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKUP_DIR="$PROJECT_DIR/new_backups"
LOG_DIR="$PROJECT_DIR/logs"
LOG_FILE="$LOG_DIR/new_backup_$(date +"%Y-%m-%d").log"
RETENTION_DAYS=7
TIMESTAMP=$(date +"%Y-%m-%d_%H-%M-%S")

# ====== Functions ======
log() {
	echo "[$(date +'%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

trap 'log "Error at line $LINENO: $(sed -n "${LINENO}p" "$0")"; exit 1' ERR

# trap '...' ERR: prints a helpful message (and exits) with the line number where
#                 the error occurred and the actual script lind that failed.
#                 This makes debugging much easier in production.


create_backup(){
#Avoiding to backup the backups if they existed within one of
#the directories we are backing up.
EXCLUDES=() 
for src in "${SOURCE_DIRS[@]}"; do
    # Only add PROJECT_DIR as exclude if it's inside this source
    if [[ "$PROJECT_DIR" == "$src"* ]]; then
        rel_path="${PROJECT_DIR#$src/}"  # strip src prefix
        EXCLUDES+=("--exclude=$rel_path")
    fi
done

for dir in "${SOURCE_DIRS[@]}"; do
	DIR_NAME=$(basename "$dir")
	BACKUP_DEST="${BACKUP_DIR}/${DIR_NAME}_${TIMESTAMP}"
	LAST_BACKUP=$(find "$BACKUP_DIR" -maxdepth 1 -type d \
	-name "${DIR_NAME}_*" | sort -r | head -1)
	if [[ -d "$dir" ]]; then
		if [[ -n "$LAST_BACKUP" ]]; then
		rsync -AaxH --delete "${EXCLUDES[@]}" \
		--link-dest="$LAST_BACKUP" "$dir/" "$BACKUP_DEST/" \
		>> "$LOG_FILE" 2>&1
		else
		rsync -AaxH --delete "${EXCLUDES[@]}" \
		"$dir/" "$BACKUP_DEST/" >> "$LOG_FILE" 2>&1
		fi
		# -A: preserves ACLs (Access Control Lists).
		# -a: archive (recursive, preserve many attributes).
		# -x: don't cross filesystem boundaries (when backing / 
		#     or backing multiple mounts.
		# -H: preserve hard links (important if source contains hard-linked
		#     files). making the backup suitable for system restoration, not
		#     just user files.
		if [[ $? -eq 0 ]]; then
			log "Successfully backed up $dir -> $BACKUP_DEST"
	
	#A good DevOps practice to have a static reference to your
	#most recent backup, without guessing which timestamp is current.
			ln -snf "$BACKUP_DEST" \
			"$BACKUP_DIR/${DIR_NAME}_latest"
		else
			log "Error backing up $dir"
		fi
	else
		log "Skipping $dir (not found)"
	fi
done
}

clean_old_backups(){
    log "Cleaning up backups older than $RETENTION_DAYS days..."
    if [[ ! -d "$BACKUP_DIR" || -z "$(ls -A "$BACKUP_DIR")" ]]; then
        log "Backup directory is empty or doesn't exist. Nothing to clean."
        return
    fi

    ## Change: Use a more reliable cleanup method based on the timestamp in the directory name.
    # This is safer than relying on file modification times (-mtime).
    local cutoff_date=$(date -d "$RETENTION_DAYS days ago" +%Y-%m-%d)

    find "$BACKUP_DIR" -maxdepth 1 -type d -name "*_????-??-??_??-??-??" \
    | while read backup_dir; do
        # Extract the date part from the directory name 
        # like '.../etc_2025-10-14_14-01-30'
        local backup_date=$(basename "$backup_dir" \
        | grep -oE '[0-9]{4}-[0-9]{2}-[0-9]{2}')
        if [[ "$backup_date" < "$cutoff_date" ]]; then
            log "Deleting old backup: $backup_dir"
            rm -rf "$backup_dir"
        fi
    done
    log "Cleanup complete."
}

clean_old_logs(){
    log "Cleaning up logs older than $RETENTION_DAYS days..."

    if [[ ! -d "$LOG_DIR" || -z "$(ls -A "$LOG_DIR")" ]]; then
        log "Log directory is empty or doesn't exist. Nothing to clean."
        return
    fi

    local cutoff_date=$(date -d "$RETENTION_DAYS days ago" +%Y-%m-%d)

    find "$LOG_DIR" -maxdepth 1 -type f -name "new_backup_????-??-??.log" \
    | while read logfile; do
        local log_date=$(basename "$logfile" | grep -oE '[0-9]{4}-[0-9]{2}-[0-9]{2}')
        if [[ "$log_date" < "$cutoff_date" ]]; then
            log "Deleting old log: $logfile"
            rm -f "$logfile"
        fi
    done

    log "Log cleanup complete."
}

# ===== Main Execution ======
mkdir -p "$BACKUP_DIR" "$LOG_DIR" "$PROJECT_DIR/logs"
ln -snf "$(basename "$LOG_FILE")" "$LOG_DIR/new_backup.log_latest"
log "Starting backup process..."
create_backup
clean_old_backups
clean_old_logs
log "Backup process completed."
sync
#In critical scripts like backups, which run automatically and may coincide
#with shutdowns, power loss, or reboot; it's a good safeguard to flush 
#filesystems buffers; forcing the kernel to write any data still in RAM to 
#disk; thus, the backup files and logs won't wait in RAM.
#this is because in default, the Linux kernel caches disk writes in RAM
#for performance, waits a little and combines multiple writes into one.
#using sync will force writes, thus if a shutdown happened during the process
#you would see that logs stopped without backup process completed. 
