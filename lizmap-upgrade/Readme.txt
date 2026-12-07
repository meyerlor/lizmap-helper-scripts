Use with care!

The script will upgrade your instance with one command.

To use, place the script into /var/www/    (this is where my LWC instances are) and call the script like:

sudo ./upgrade_lizmap.sh exampleinstance lizmap-web-client-3.9.2.zip

No trailing "/" after exampleinstance  !!

The script will first create a copy of the exampleinstance folder "exampleinstance_backup_TIMESTAMP", so if things go wrong,
just delete "exampleinstance" and rename "exampleinstance_backup_TIMESTAMP" to "exampleinstance".

What it preserves across the upgrade (everything below is per-instance state, never upstream code):
- the whole lizmap/var directory - config (incl. the [theme] section), lizmap-theme-config (generated theme.css + uploaded logo/background images), db, logs, uploads, mails, Jelix themes/overloads. Only PHP sessions are skipped.
- custom (non-"default") themes under lizmap/www/themes. The upstream "default" theme is always refreshed from the zip so shipped changes take effect.
- custom lizmap/www/css, lizmap/www/js and lizmap/www/altiprofil
- lizmap/my-packages and lizmap/lizmap-modules
- non-upstream folders under lizmap/install (e.g. a repository path holding QGIS projects); the upstream "tools" and "uninstall" folders are left to the zip

After swapping in the new version it runs lizmap/install/installer.php and resets ownership/permissions to www-data.

Admin theme check:
The admin "Theme" (Administration > Theme) is only applied through the generated lizmap/var/lizmap-theme-config/theme.css plus the uploaded logo/background images in that folder - the colors in lizmapConfig.ini.php alone are not enough. The script runs check_theme before and after the upgrade and warns if theme.css or a referenced logo/background image is missing. If it reports that the theme was LOST during this run, restore lizmap/var/lizmap-theme-config from the backup folder.

Because the whole lizmap/var is now preserved, you no longer need to add individual folders to the script for most customisations. Only non-standard locations outside the folders listed above still need to be added to the preserve/restore blocks of the script.
