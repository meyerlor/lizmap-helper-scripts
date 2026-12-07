#!/bin/bash

# Lizmap Instance Update Script
# This script automates the upgrade process for Lizmap instances on Ubuntu

set -e  # Exit on any error

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Function to print colored output
print_status() {
    echo -e "${BLUE}[INFO]${NC} $1"
}

print_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $1"
}

print_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

print_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

# Function to check if running as root or with sudo
check_permissions() {
    if [[ $EUID -eq 0 ]]; then
        print_warning "Running as root. Make sure file permissions are set correctly after upgrade."
    fi
}

# Function to validate paths
validate_path() {
    local path="$1"
    local type="$2"
    
    if [[ ! -e "$path" ]]; then
        print_error "$type path does not exist: $path"
        return 1
    fi
    return 0
}

# Function to create backup
create_backup() {
    local instance_path="$1"
    local backup_dir="${instance_path}_backup_$(date +%Y%m%d_%H%M%S)"
    
    # Messages go to stderr: stdout is captured by the caller as the path
    print_status "Creating backup at: $backup_dir" >&2
    cp -r "$instance_path" "$backup_dir"

    if [[ $? -eq 0 ]]; then
        print_success "Backup created successfully" >&2
        echo "$backup_dir"
    else
        print_error "Failed to create backup" >&2
        exit 1
    fi
}

# Function to check the admin "Theme" (Administration > Theme) of an instance.
# The settings live in the [theme] section of var/config/lizmapConfig.ini.php,
# but the web client only applies them through the generated file
# var/lizmap-theme-config/theme.css (plus the uploaded logo/background images
# in the same folder). Sets THEME_PROBLEMS to the number of missing files.
check_theme() {
    local var_path="$1/lizmap/var"
    local label="$2"
    local ini="$var_path/config/lizmapConfig.ini.php"
    local theme_dir="$var_path/lizmap-theme-config"
    THEME_PROBLEMS=0

    [[ -f "$ini" ]] || return 0
    local section
    section=$(sed -n '/^\[theme\]/,/^\[/{/^\[/d;p}' "$ini")
    [[ -n "$(printf '%s' "$section" | tr -d '[:space:]')" ]] || return 0

    local key val
    for key in headerLogo headerBackgroundImage; do
        val=$(printf '%s\n' "$section" | sed -n "s/^${key}[[:space:]]*=[[:space:]]*//p" | head -1 | sed 's/^"\(.*\)"[[:space:]]*$/\1/')
        if [[ -n "$val" && ! -f "$theme_dir/$val" ]]; then
            print_warning "[$label] Theme $key '$val' is set but missing in $theme_dir"
            THEME_PROBLEMS=$((THEME_PROBLEMS + 1))
        fi
    done

    if [[ ! -s "$theme_dir/theme.css" ]]; then
        print_warning "[$label] Theme is configured but $theme_dir/theme.css is missing -> colors/logo are not applied (open Administration > Theme and save once to regenerate it)"
        THEME_PROBLEMS=$((THEME_PROBLEMS + 1))
    fi
}

# Function to preserve important files/directories
preserve_files() {
    local instance_path="$1"
    local temp_dir="$2"
    
    print_status "Preserving configuration and data files..."
    
    # Create temporary preservation directory
    mkdir -p "$temp_dir/preserved"
    
    # Preserve the WHOLE lizmap/var directory (everything except PHP
    # sessions). It only holds instance state, never upstream code:
    #   config/               lizmapConfig.ini.php incl. the [theme] section
    #                         (colors, logo names, additional CSS), profiles...
    #   lizmap-theme-config/  theme.css generated from the admin "Theme" page
    #                         + uploaded header logo / background images
    #   themes/, overloads/   Jelix per-instance theme/template overrides
    #   db/, log/, uploads/, mails/
    # Picking single sub-folders lost the admin theme (theme.css + logos)
    # whenever a folder was missed; the colors stayed in the ini but were
    # no longer applied because theme.css is only rewritten on an admin save.
    if [[ -d "$instance_path/lizmap/var" ]]; then
        rsync -a --exclude='/sessions/' "$instance_path/lizmap/var/" "$temp_dir/preserved/var/"
        print_status "Preserved lizmap/var (config, theme, db, logs, uploads, overrides)"
    fi

    # Preserve my-packages (custom Composer packages added per-instance)
    if [[ -d "$instance_path/lizmap/my-packages" ]]; then
        cp -r "$instance_path/lizmap/my-packages" "$temp_dir/preserved/"
        print_status "Preserved my-packages"
    fi

    # Preserve non-upstream folders in lizmap/install (e.g. a repository
    # path like lizmap/install/<name>/ holding QGIS projects). restore_files
    # already restores $temp_dir/preserved/install, but nothing filled it,
    # so such data was deleted together with the old lizmap/ folder.
    if [[ -d "$instance_path/lizmap/install" ]]; then
        while IFS= read -r -d '' install_dir; do
            case "$(basename "$install_dir")" in
                tools|uninstall) continue ;;   # shipped by upstream
            esac
            mkdir -p "$temp_dir/preserved/install"
            cp -a "$install_dir" "$temp_dir/preserved/install/"
            print_status "Preserved custom install folder: $(basename "$install_dir")"
        done < <(find "$instance_path/lizmap/install" -mindepth 1 -maxdepth 1 -type d -print0)
    fi

    # Preserve admin-added custom themes only (NOT the upstream 'default'
    # theme, which must be replaced by every upgrade so default-theme
    # changes shipped with the new Lizmap version take effect).
    if [[ -d "$instance_path/lizmap/www/themes" ]]; then
        local preserved_any_theme=0
        while IFS= read -r -d '' theme_dir; do
            theme_name=$(basename "$theme_dir")
            if [[ "$theme_name" == "default" ]]; then
                continue
            fi
            mkdir -p "$temp_dir/preserved/themes"
            cp -r "$theme_dir" "$temp_dir/preserved/themes/"
            preserved_any_theme=1
        done < <(find "$instance_path/lizmap/www/themes" -mindepth 1 -maxdepth 1 -type d -print0)

        if [[ $preserved_any_theme -eq 1 ]]; then
            print_status "Preserved custom (non-default) themes"
        else
            print_status "No non-default themes to preserve (default theme will be refreshed from the new zip)"
        fi
    fi
    
    # Preserve any custom modifications in www/css or www/js
    if [[ -d "$instance_path/lizmap/www/css" ]]; then
        mkdir -p "$temp_dir/preserved/www"
        cp -r "$instance_path/lizmap/www/css" "$temp_dir/preserved/www/"
        print_status "Preserved custom CSS"
    fi
    
    if [[ -d "$instance_path/lizmap/www/js" ]]; then
        mkdir -p "$temp_dir/preserved/www"
        cp -r "$instance_path/lizmap/www/js" "$temp_dir/preserved/www/"
        print_status "Preserved custom JavaScript"
    fi
    
    if [[ -d "$instance_path/lizmap/www/altiprofil" ]]; then
        mkdir -p "$temp_dir/preserved/www"
        cp -r "$instance_path/lizmap/www/altiprofil" "$temp_dir/preserved/www/"
        print_status "Preserved AltiProfil"
    fi
    
    # Preserve custom lizmap modules
    if [[ -d "$instance_path/lizmap/lizmap-modules" ]]; then
        cp -r "$instance_path/lizmap/lizmap-modules" "$temp_dir/preserved/"
        print_status "Preserved custom lizmap modules"
    fi
}

# Function to extract new lizmap version
extract_lizmap() {
    local zip_path="$1"
    local temp_dir="$2"
    
    cd "$temp_dir"
    unzip -q "$zip_path" >&2
    
    # Find the extracted directory (it might have version number in name)
    local extracted_dir=$(find . -maxdepth 1 -type d -name "*lizmap*" | head -1)
    
    if [[ -z "$extracted_dir" ]]; then
        print_error "Could not find extracted Lizmap directory" >&2
        exit 1
    fi
    
    # Clean the directory name (remove leading ./)
    extracted_dir=$(basename "$extracted_dir")
    echo "$extracted_dir"
}

# Function to restore preserved files
restore_files() {
    local instance_path="$1"
    local temp_dir="$2"
    
    print_status "Restoring preserved files..."
    
    # Restore lizmap/var on top of the fresh skeleton from the zip: every
    # old file wins, new skeleton files (.empty etc.) are kept.
    if [[ -d "$temp_dir/preserved/var" ]]; then
        mkdir -p "$instance_path/lizmap/var"
        rsync -a "$temp_dir/preserved/var/" "$instance_path/lizmap/var/"
        print_status "Restored lizmap/var (config, theme, db, logs, uploads, overrides)"
    fi

    # Restore my-packages
    if [[ -d "$temp_dir/preserved/my-packages" ]]; then
        cp -r "$temp_dir/preserved/my-packages" "$instance_path/lizmap/"
        print_status "Restored my-packages"
    fi

    # Restore admin-added themes (the upstream 'default' theme intentionally
    # never enters $temp_dir/preserved/themes during preserve_files, so it
    # is left alone here and serves the freshly extracted version).
    if [[ -d "$temp_dir/preserved/themes" ]]; then
        mkdir -p "$instance_path/lizmap/www/themes"
        while IFS= read -r -d '' theme_dir; do
            cp -r "$theme_dir" "$instance_path/lizmap/www/themes/"
        done < <(find "$temp_dir/preserved/themes" -mindepth 1 -maxdepth 1 -type d -print0)
        print_status "Restored custom (non-default) themes"
    fi
    
    # Restore custom CSS/JS
    if [[ -d "$temp_dir/preserved/www/css" ]]; then
        cp -r "$temp_dir/preserved/www/css" "$instance_path/lizmap/www/"
        print_status "Restored custom CSS"
    fi
    
    if [[ -d "$temp_dir/preserved/www/js" ]]; then
        cp -r "$temp_dir/preserved/www/js" "$instance_path/lizmap/www/"
        print_status "Restored custom JavaScript"
    fi
    
    if [[ -d "$temp_dir/preserved/www/altiprofil" ]]; then
        cp -r "$temp_dir/preserved/www/altiprofil" "$instance_path/lizmap/www/"
        print_status "Restored AltiProfil"
    fi
    # Restore GIS data in install directory
    if [[ -d "$temp_dir/preserved/install" ]]; then
        # Create install directory if it doesn't exist in new version
        mkdir -p "$instance_path/lizmap/install"
        
        # Copy all preserved install subdirectories
        cp -r "$temp_dir/preserved/install"/* "$instance_path/lizmap/install/"
        print_status "Restored GIS data and custom install directories"
    fi
    
    # Restore custom lizmap modules
    if [[ -d "$temp_dir/preserved/lizmap-modules" ]]; then
        # Create lizmap-modules directory if it doesn't exist in new version
        mkdir -p "$instance_path/lizmap/lizmap-modules"
        
        # Copy only if files exist
        shopt -s nullglob
        files=("$temp_dir/preserved/lizmap-modules"/*)
        if [[ ${#files[@]} -gt 0 ]]; then
            cp -r "${files[@]}" "$instance_path/lizmap/lizmap-modules/"
            print_status "Restored custom lizmap modules"
        else
            print_status "Lizmap-modules directory was empty - nothing to restore"
        fi
        shopt -u nullglob
    fi
}

# Function to set proper permissions
set_permissions() {
    local instance_path="$1"
    
    print_status "Setting proper permissions..."
    
    # Count files and directories for progress indication
    print_status "Analyzing directory structure..."
    local total_dirs=$(find "$instance_path" -type d 2>/dev/null | wc -l)
    local total_files=$(find "$instance_path" -type f 2>/dev/null | wc -l)
    print_status "Found $total_dirs directories and $total_files files"
    
    # Set ownership to www-data (common web server user on Ubuntu)
    print_status "Setting ownership to www-data:www-data for entire instance..."
    if chown -R www-data:www-data "$instance_path" 2>&1; then
        print_success "Ownership set successfully"
    else
        print_warning "Some ownership changes may have failed (this might be normal)"
    fi
    
    # Set directory permissions
    print_status "Setting directory permissions (755) for $total_dirs directories..."
    find "$instance_path" -type d -exec chmod 755 {} \; 2>&1 | while read line; do
        [[ -n "$line" ]] && print_warning "$line"
    done
    print_success "Directory permissions set"
    
    # Set file permissions
    print_status "Setting file permissions (644) for $total_files files..."
    find "$instance_path" -type f -exec chmod 644 {} \; 2>&1 | while read line; do
        [[ -n "$line" ]] && print_warning "$line"
    done
    print_success "File permissions set"
    
    # Set specific permissions for lizmap directories
    if [[ -d "$instance_path/lizmap/var" ]]; then
        print_status "Setting enhanced permissions for lizmap/var directory..."
        chmod -R 775 "$instance_path/lizmap/var"
        chown -R www-data:www-data "$instance_path/lizmap/var"
        print_success "lizmap/var permissions set"
    else
        print_warning "lizmap/var directory not found - skipping"
    fi
    
    if [[ -d "$instance_path/lizmap/www" ]]; then
        print_status "Setting permissions for lizmap/www directory..."
        chmod -R 755 "$instance_path/lizmap/www"
        chown -R www-data:www-data "$instance_path/lizmap/www"
        print_success "lizmap/www permissions set"
    else
        print_warning "lizmap/www directory not found - skipping"
    fi
    
    print_success "All permissions set successfully"
}

# Main upgrade function
main() {
    # Check if correct number of arguments provided
    if [[ $# -ne 2 ]]; then
        print_error "Usage: $0 <instance_name> <zip_filename>"
        print_error "Example: $0 vetter lizmap-web-client-3.9.0-rc.3.zip"
        print_error "Note: Paths are relative to script location (/var/www)"
        exit 1
    fi
    
    # Get script directory (should be /var/www)
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    
    # Build full paths from relative arguments
    INSTANCE_PATH="$SCRIPT_DIR/$1"
    ZIP_PATH="$SCRIPT_DIR/$2"
    
    # Remove trailing slashes from paths
    INSTANCE_PATH=$(echo "$INSTANCE_PATH" | sed 's:/*$::')
    ZIP_PATH=$(echo "$ZIP_PATH" | sed 's:/*$::')
    
    print_status "Starting Lizmap Upgrade Process"
    print_status "================================"
    print_status "Script location: $SCRIPT_DIR"
    
    # Check permissions
    check_permissions
    
    # Validate inputs
    validate_path "$INSTANCE_PATH" "Instance" || exit 1
    validate_path "$ZIP_PATH" "ZIP file" || exit 1
    
    # Show what will be upgraded
    print_status "Instance to upgrade: $INSTANCE_PATH"
    print_status "Using ZIP file: $ZIP_PATH"
    
    # Confirm before proceeding
    echo ""
    print_warning "This will upgrade the Lizmap instance: $1"
    print_warning "Using the ZIP file: $2"
    #read -p "Do you want to continue? (y/N): " -n 1 -r
   #echo ""
   #
   #if [[ ! $REPLY =~ ^[Yy]$ ]]; then
   #    print_status "Upgrade cancelled by user"
   #    exit 0
   #fi
    
    # Check the admin theme before touching anything, so problems that
    # already existed are not blamed on this upgrade
    check_theme "$INSTANCE_PATH" "before upgrade"
    THEME_PROBLEMS_BEFORE=$THEME_PROBLEMS

    # Create temporary directory
    TEMP_DIR=$(mktemp -d)
    print_status "Using temporary directory: $TEMP_DIR"
    
    # Create backup
    BACKUP_PATH=$(create_backup "$INSTANCE_PATH")
    
    # Preserve important files
    preserve_files "$INSTANCE_PATH" "$TEMP_DIR"
    
    # Extract new version
    print_status "Extracting new Lizmap version..."
    EXTRACTED_DIR=$(extract_lizmap "$ZIP_PATH" "$TEMP_DIR")
    print_status "Extracted directory: $EXTRACTED_DIR"
    
    # Remove old lizmap directory (keep backup)
    print_status "Removing old Lizmap installation..."
    rm -rf "$INSTANCE_PATH/lizmap"
    
    # Copy new version
    print_status "Installing new Lizmap version..."
    cp -r "$TEMP_DIR/$EXTRACTED_DIR"/* "$INSTANCE_PATH/"
    
    # Restore preserved files
    restore_files "$INSTANCE_PATH" "$TEMP_DIR"

    # Verify the admin theme survived the file swap
    check_theme "$INSTANCE_PATH" "after upgrade"
    THEME_PROBLEMS_AFTER=$THEME_PROBLEMS

    # Remove installer state so installer.php runs a fresh install
    rm -f "$INSTANCE_PATH/lizmap/var/config/installer.ini.php"
    
    # Set proper permissions
    set_permissions "$INSTANCE_PATH"
    
    # Clear compiled cache so installer picks up new files
    rm -rf "$INSTANCE_PATH/temp/lizmap/"
    mkdir -p "$INSTANCE_PATH/temp/lizmap/"
    chown www-data:www-data "$INSTANCE_PATH/temp/lizmap/"
    
    # Run Lizmap installer/updater if it exists
    if [[ -f "$INSTANCE_PATH/lizmap/install/installer.php" ]]; then
        print_status "Running Lizmap installer..."
        cd "$INSTANCE_PATH/lizmap/install"
        php installer.php
    fi
    
    # Clean up temporary directory
    print_status "Cleaning up temporary files..."
    rm -rf "$TEMP_DIR"
    
    # Final status
    echo ""
    print_success "Lizmap upgrade completed successfully!"
    print_success "Backup created at: $BACKUP_PATH"
    if [[ $THEME_PROBLEMS_AFTER -gt $THEME_PROBLEMS_BEFORE ]]; then
        print_error "Custom theme files were LOST during this upgrade - copy lizmap/var/lizmap-theme-config from the backup!"
    elif [[ $THEME_PROBLEMS_AFTER -gt 0 ]]; then
        print_warning "Custom theme was already incomplete BEFORE this upgrade (see warnings above) - not caused by this run."
    fi
    print_status "Please test your Lizmap instance and verify everything works correctly."
    print_status "If you encounter issues, you can restore from the backup."
    
    echo ""
    print_status "Recommended next steps:"
    echo "1. Clear your browser cache"
    echo "2. Test the Lizmap interface"
    echo "3. Check the logs for any errors"
    echo "4. Verify your projects are working correctly"
    
    if [[ -f "$INSTANCE_PATH/lizmap/var/log/messages.log" ]]; then
        echo "5. Check Lizmap logs: tail -f $INSTANCE_PATH/lizmap/var/log/messages.log"
    fi
}

# Run main function
main "$@"