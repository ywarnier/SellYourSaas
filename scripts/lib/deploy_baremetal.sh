#!/bin/bash
#
# Baremetal per-tenant runtime and provisioning helpers.
# Sourced by action_deploy_undeploy.sh, action_suspend_unsuspend.sh,
# action_customurl_instance.sh and action_upgrade_instance.sh when
# deploymentmode=baremetal (the default).
#
# Shared steps stay in the action scripts: DNS (BIND), MariaDB, cron,
# cliafter, and instance/database archiving.

# Functions below are the public API called by the action scripts.
# Caller scripts assign the globals used here (mode, osusername, fqn, ...).
# shellcheck disable=SC2154

deploy_prepare_user_and_dirs() {
# Create user and directory

if [[ "$mode" == "deployall" ]]; then

	echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Create user $osusername with home into $targetdir/$osusername"

	id -u $osusername
	notfound=$?
	echo notfound=$notfound

	if [[ $notfound == 0 ]]
	then
		echo "$osusername seems to already exists"
	else
		echo "perl -e'print crypt(\"'XXXXXX'\", "saltsalt")'"
		export passcrypted=`perl -e'print crypt("'$ospassword'", "saltsalt")'`
		echo "useradd -m -d $targetdir/$osusername -p 'YYYYYY' -s '/bin/secureBash' $osusername"
		useradd -m -d $targetdir/$osusername -p "$passcrypted" -s '/bin/secureBash' $osusername
		if [[ "$?x" != "0x" ]]; then
			echo Error failed to create user $osusername
			echo "Failed to deployall instance $instancename.$domainname with: useradd -m -d $targetdir/$osusername -p XXXXXX -s '/bin/secureBash' $osusername" | mail -aFrom:$EMAILFROM -s "[Alert] Pb in deployment" $EMAILTO
			exit 13
		fi
		chmod -R go-rwx $targetdir/$osusername
	fi

	if [[ -d $targetdir/$osusername ]]
	then
		echo "$targetdir/$osusername exists. good."
	else
		mkdir $targetdir/$osusername
		chmod -R go-rwx $targetdir/$osusername
	fi

	if [[ "$sshaccesstype" > "0" ]]; then
		if [[ ! -f "/etc/jailkit/jk_init.ini" ]]; then
			echo "Error failed to find jailkit package in your system"
		else
			chrootdir=`grep '^chrootdir=' /etc/sellyoursaas.conf | cut -d '=' -f 2`
			if [[ "x$chrootdir" == "x" ]]; then
				echo "Error your jailkit chroot directory is not defined in sellyoursaas.conf"
			else
				if [[ ! -d "$chrootdir" ]]; then
					echo "Create $chrootdir directory"
					mkdir $chrootdir
				fi

				privatejailtemplatename=`grep '^privatejailtemplatename=' /etc/sellyoursaas.conf | cut -d '=' -f 2`
				commonjailtemplatename=`grep '^commonjailtemplatename=' /etc/sellyoursaas.conf | cut -d '=' -f 2`

				echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Create jailkit chroot directory for user $osusername"
				echo "chrootdir = $chrootdir"
				echo "privatejailtemplatename = $privatejailtemplatename"
				echo "commonjailtemplatename = $commonjailtemplatename"

				# Common users jail
				if [[ "$sshaccesstype" == "1" ]]; then
					if [[ "x$commonjailtemplatename" == "x" ]]; then
						echo "Error your jailkit common template name is not defined in sellyoursaas.conf"
					else
						if [[ ! -d "$chrootdir/$commonjailtemplatename" ]]; then
							echo "Common jail directory $chrootdir/$commonjailtemplatename not exists, try to create it"
							if [[ -f "$templatesdir/$commonjailtemplatename.tar.zst" ]]; then
									echo "tar -I zstd -xf $templatesdir/$commonjailtemplatename.tar.zst --directory $chrootdir/"
									tar -I zstd -xf $templatesdir/$commonjailtemplatename.tar.zst --directory $chrootdir/
							else
								if [[ -f "$templatesdir/$commonjailtemplatename.tgz" ]]; then
									echo "tar -xzf $templatesdir/$commonjailtemplatename.tgz --directory $chrootdir/"
									tar -xzf $templatesdir/$commonjailtemplatename.tgz --directory $chrootdir/
								else
									echo "Failed to get jailkit common template $templatesdir/$commonjailtemplatename.[tgz|tar.zst]"
									exit 14
								fi
							fi
						fi
						if [[ ! -d "$chrootdir/$commonjailtemplatename$targetdir/$osusername" ]]; then
							echo "mkdir -p $chrootdir/$commonjailtemplatename$targetdir/$osusername"
							mkdir -p $chrootdir/$commonjailtemplatename$targetdir/$osusername
						fi
						echo "jk_jailuser -s /bin/bash -n -j $chrootdir/$commonjailtemplatename/ $osusername"
						jk_jailuser -s /bin/bash -n -j $chrootdir/$commonjailtemplatename/ $osusername
						# check if already mounted
						if mountpoint -q $chrootdir/$commonjailtemplatename$targetdir/$osusername
						then
							echo "$chrootdir/$commonjailtemplatename$targetdir/$osusername is already mounted"
						else
							echo "mount $targetdir/$osusername $chrootdir/$commonjailtemplatename$targetdir/$osusername -o bind"
							mount $targetdir/$osusername $chrootdir/$commonjailtemplatename$targetdir/$osusername -o bind
						fi
						# check if already declared in /etc/fstab
						if grep -q "$chrootdir/$commonjailtemplatename$targetdir/$osusername" /etc/fstab
						then
							echo "$chrootdir/$commonjailtemplatename$targetdir/$osusername is already declared in /etc/fstab"
						else
							echo "$targetdir/$osusername $chrootdir/$commonjailtemplatename$targetdir/$osusername bind defaults,bind 0 >> /etc/fstab"
							echo "$targetdir/$osusername $chrootdir/$commonjailtemplatename$targetdir/$osusername bind defaults,bind 0" >> /etc/fstab
						fi
					fi
				else
					# Private users jail
					if [[ "$sshaccesstype" == "2" ]]; then
						if [[ ! -d "$chrootdir/$osusername" ]]; then
							if [[ "x$privatejailtemplatename" != "x" && -f "$templatesdir/$privatejailtemplatename.tar.zst" ]]; then
								echo "tar -I zstd -xf $templatesdir/$privatejailtemplatename.tar.zst --directory $chrootdir/"
								tar -I zstd -xf $templatesdir/$privatejailtemplatename.tar.zst --directory $chrootdir/
								echo "mv $chrootdir/$privatejailtemplatename $chrootdir/$osusername"
								mv $chrootdir/$privatejailtemplatename $chrootdir/$osusername
							else
								if [[ "x$privatejailtemplatename" != "x" && -f "$templatesdir/$privatejailtemplatename.tgz" ]]; then
									echo "tar -xzf $templatesdir/$privatejailtemplatename.tgz --directory $chrootdir/"
									tar -xzf $templatesdir/$privatejailtemplatename.tgz --directory $chrootdir/
									echo "mv $chrootdir/$privatejailtemplatename $chrootdir/$osusername"
									mv $chrootdir/$privatejailtemplatename $chrootdir/$osusername
								else
									echo "jk_init -c /etc/jailkit/jk_init.ini $chrootdir/$osusername extendedshell limitedshell groups sftp rsync editors git php mysqlclient"
									jk_init -c /etc/jailkit/jk_init.ini $chrootdir/$osusername extendedshell limitedshell groups sftp rsync editors git php mysqlclient >/dev/null 2>&1
								fi
							fi
							echo "mkdir -p $chrootdir/$osusername$targetdir/$osusername"
							mkdir -p $chrootdir/$osusername$targetdir/$osusername
						fi
						echo "jk_jailuser -s /bin/bash -n -j $chrootdir/$osusername/ $osusername"
						jk_jailuser -s /bin/bash -n -j $chrootdir/$osusername/ $osusername
						# check if already mounted
						if mountpoint -q $chrootdir/$osusername$targetdir/$osusername
						then
							echo "$chrootdir/$osusername$targetdir/$osusername is already mounted"
						else
							echo "mount $targetdir/$osusername $chrootdir/$osusername$targetdir/$osusername -o bind"
							mount $targetdir/$osusername $chrootdir/$osusername$targetdir/$osusername -o bind
						fi
						# check if already declared in /etc/fstab
						if grep -q "$chrootdir/$osusername$targetdir/$osusername" /etc/fstab
						then
							echo "$chrootdir/$osusername$targetdir/$osusername is already declared in /etc/fstab"
						else
							echo "$targetdir/$osusername $chrootdir/$osusername$targetdir/$osusername bind defaults,bind 0 >> /etc/fstab"
							echo "$targetdir/$osusername $chrootdir/$osusername$targetdir/$osusername bind defaults,bind 0" >> /etc/fstab
						fi
					fi
				fi
			fi
		fi
	fi
fi
}

deploy_remove_logs_and_jail() {
if [[ "$mode" == "undeploy" || "$mode" == "undeployall" ]]; then

	echo rm -f $targetdir/$osusername/$dbname/*.log
	rm -f $targetdir/$osusername/$dbname/*.log >/dev/null 2>&1
	echo rm -f $targetdir/$osusername/$dbname/*.log.*
	rm -f $targetdir/$osusername/$dbname/*.log.* >/dev/null 2>&1

	if [[ "$sshaccesstype" > "0" ]]; then

		if [[ ! -f "/etc/jailkit/jk_init.ini" ]]; then
			echo "Error failed to find jailkit package in your system"
		else
			chrootdir=`grep '^chrootdir=' /etc/sellyoursaas.conf | cut -d '=' -f 2`
			if [[ "x$chrootdir" == "x" ]]; then
				Error your jailkit chroot directory is not defined in sellyoursaas.conf
			else
				if [[ -d "$chrootdir" ]]; then

					commonjailtemplatename=`grep '^commonjailtemplatename=' /etc/sellyoursaas.conf | cut -d '=' -f 2`

					echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Remove jailkit chroot directory for user $osusername"
					echo "chrootdir = $chrootdir"
					echo "commonjailtemplatename = $commonjailtemplatename"

					# Common users jail
					if [[ "$sshaccesstype" == "1" ]]; then
						if [[ "x$commonjailtemplatename" == "x" ]]; then
							echo "Error your jailkit common template name is not defined in sellyoursaas.conf"
						else
							if [[ -d "$chrootdir/$commonjailtemplatename" ]]; then
								echo "umount $chrootdir/$commonjailtemplatename$targetdir/$osusername"
								umount $chrootdir/$commonjailtemplatename$targetdir/$osusername
								echo "rm -Rf $chrootdir/$commonjailtemplatename$targetdir/$osusername"
								rm -Rf $chrootdir/$commonjailtemplatename$targetdir/$osusername
								echo 'sed -i "/$osusername/d" $chrootdir/$commonjailtemplatename/etc/passwd'
								sed -i "/$osusername/d" $chrootdir/$commonjailtemplatename/etc/passwd
								echo 'sed -i "/$osusername/d" $chrootdir/$commonjailtemplatename/etc/group'
								sed -i "/$osusername/d" $chrootdir/$commonjailtemplatename/etc/group
							else
								echo "Failed to find common jail $chrootdir/$commonjailtemplatename"
							fi
						fi
					else
						# Private users jail
						if [[ "$sshaccesstype" == "2" ]]; then
							if [[ -d "$chrootdir/$osusername" ]]; then
								echo "umount $chrootdir/$osusername$targetdir/$osusername"
								umount $chrootdir/$osusername$targetdir/$osusername
								echo "rm -Rf $chrootdir/$osusername"
								rm -Rf $chrootdir/$osusername
							else
								echo "Failed to find private jail $chrootdir/$osusername"
							fi
						fi
					fi
					echo 'sed -i "/$osusername/d" /etc/fstab'
					sed -i "/$osusername/d" /etc/fstab
					# to prevent error "user osuxxxxx is currently used by process xxxx"
					echo "killall -u $osusername; sleep 2"
					killall -u $osusername; sleep 2
					echo "usermod -d $targetdir/$osusername --shell /bin/false $osusername"
					usermod -d $targetdir/$osusername --shell /bin/false $osusername
				fi
			fi
		fi
	fi

fi
}

deploy_instance_files() {
# Deploy files

if [[ "$mode" == "deploy" || "$mode" == "deployall" || "$mode" == "deployoption" ]]; then

	echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Deploy files"

	echo "Create dir for instance = $targetdir/$osusername/$dbname"
	mkdir -p $targetdir/$osusername/$dbname

	echo `date +'%Y-%m-%d %H:%M:%S'`" Check dirwithsources1=$dirwithsources1 targetdirwithsources1=$targetdirwithsources1"
	if [ -d $dirwithsources1 ]; then
		if [[ "x$targetdirwithsources1" != "x" ]]; then
			mkdir -p $targetdirwithsources1

			# Check local cache
			echo "Remote cache file (archive on NFS dir) should be: $dirwithsources1.tar.zst"
			if [ -f "$dirwithsources1.tar.zst" ]; then
				datesource=`date -r $dirwithsources1.tar.zst +"%Y%m%d"`
			else
				datesource=0
			fi

			if [ -f "/tmp/cache$dirwithsources1.tar.zst" ]; then
				datecache=`date -r /tmp/cache$dirwithsources1.tar.zst +"%Y%m%d"`
			else
				if [ -f "/tmp/cache$dirwithsources1.tgz" ]; then
					datecache=`date -r /tmp/cache$dirwithsources1.tgz +"%Y%m%d"`
				else
					datecache=0
				fi
			fi

			datecachets=$(date -d "${datecache}" +%s)
			now=$(date +%s)
			datecacheage=$(( (now - datecachets) / 86400 ))

			echo `date +'%Y-%m-%d %H:%M:%S'`" datesource (archive on NFS dir)=$datesource - datecache (archive on local dir)=$datecache - age of datecache=$datecacheage"

			if [ $datecache -eq 0 -o $datesource -gt $datecache -o "$datecacheage" -gt 7 ]; then
				echo `date +'%Y-%m-%d %H:%M:%S'`" Local cache does not exists or is too old, we recreate local cache from NFS dir"
				mkdir -p "/tmp/cache$dirwithsources1"
				#echo "cp -r $dirwithsources1/. /tmp/cache$dirwithsources1"

				if [[ -f $dirwithsources1.tar.zst ]]; then
					# Archive file available into the NFS remote directory /home/admin/wwwroot/dolibarr_documents/sellyoursaas/git, so we copy it locally into /tmp/...
					echo "cp $dirwithsources1.tar.zst  /tmp/cache$dirwithsources1.tar.zst"
					cp $dirwithsources1.tar.zst  /tmp/cache$dirwithsources1.tar.zst
				else
					if [ -f $dirwithsources1.tgz ]; then
						echo "cp $dirwithsources1.tgz  /tmp/cache$dirwithsources1.tgz"
						cp $dirwithsources1.tgz  /tmp/cache$dirwithsources1.tgz
					else
						cd $dirwithsources1/.
						echo "tar c -I gzip --exclude-vcs --exclude-from=$scriptdir/git_update_sources.exclude -f /tmp/cache$dirwithsources1.tgz ."
						#cp -r $dirwithsources1/. $targetdirwithsources1
						tar c -I gzip --exclude-vcs --exclude-from=$scriptdir/git_update_sources.exclude -f /tmp/cache$dirwithsources1.tgz .
					fi
				fi
			fi

			if [[ -f /tmp/cache$dirwithsources1.tar.zst ]]; then
				echo `date +'%Y-%m-%d %H:%M:%S'`" Local zst cache found for src 1. We use it with: tar -I zstd -xf /tmp/cache$dirwithsources1.tar.zst --directory $targetdirwithsources1/"
				tar -I zstd -xf /tmp/cache$dirwithsources1.tar.zst --directory $targetdirwithsources1/
			else
				if [ -f /tmp/cache$dirwithsources1.tgz ]; then
					echo `date +'%Y-%m-%d %H:%M:%S'`" Local tgz cache found for src 1. We use it with: tar -xzf /tmp/cache$dirwithsources1.tgz --directory $targetdirwithsources1/"
					tar -xzf /tmp/cache$dirwithsources1.tgz --directory $targetdirwithsources1/
				else
					# If both remote and local cache does not exists. Should not happen
                    echo `date +'%Y-%m-%d %H:%M:%S'`" Warning: Both remote and local cache does not exists. Should not happen (very slow on NFS)."
	                echo "cp -r $dirwithsources1/. $targetdirwithsources1"
    	            cp -r $dirwithsources1/. $targetdirwithsources1
    	        fi
            fi
		fi
	fi
	echo `date +'%Y-%m-%d %H:%M:%S'`" Check dirwithsources2=$dirwithsources2 targetdirwithsources2=$targetdirwithsources2"
	if [ -d $dirwithsources2 ]; then
		if [[ "x$targetdirwithsources2" != "x" ]]; then
			mkdir -p $targetdirwithsources2

			# Check local cache

			if [ -f "$dirwithsources2.tar.zst" ]; then
				datesource=`date -r $dirwithsources2.tar.zst +"%Y%m%d"`
			else
				datesource=0
			fi

			if [ -f "/tmp/cache$dirwithsources2.tar.zst" ]; then
				datecache=`date -r /tmp/cache$dirwithsources2.tar.zst +"%Y%m%d"`
			else
				if [ -f "/tmp/cache$dirwithsources2.tgz" ]; then
					datecache=`date -r /tmp/cache$dirwithsources2.tgz +"%Y%m%d"`
				else
					datecache=0
				fi
			fi

			datecachets=$(date -d "${datecache}" +%s)
			now=$(date +%s)
			datecacheage=$(( (now - datecachets) / 86400 ))

			echo `date +'%Y-%m-%d %H:%M:%S'`" datesource (archive on NFS dir)=$datesource - datecache (archive on local dir)=$datecache - age of datecache=$datecacheage"

			if [ $datecache -eq 0 -o $datesource -gt $datecache -o "$datecacheage" -gt 7 ]; then
				echo `date +'%Y-%m-%d %H:%M:%S'`" Local cache does not exists or is too old, we recreate local cache from NFS dir"
				mkdir -p "/tmp/cache$dirwithsources2"
				#echo "cp -r $dirwithsources2/. /tmp/cache$dirwithsources2"

				if [[ -f $dirwithsources2.tar.zst ]]; then
					# Archive file available into the NFS remote directory /home/admin/wwwroot/dolibarr_documents/sellyoursaas/git, so we copy it locally into /tmp/...
					echo "cp $dirwithsources2.tar.zst  /tmp/cache$dirwithsources2.tar.zst"
					cp $dirwithsources2.tar.zst  /tmp/cache$dirwithsources2.tar.zst
				else
					if [ -f $dirwithsources2.tgz ]; then
						echo "cp $dirwithsources2.tgz  /tmp/cache$dirwithsources2.tgz"
						cp $dirwithsources2.tgz  /tmp/cache$dirwithsources2.tgz
					else
						cd $dirwithsources2/.
						echo "tar c -I gzip --exclude-vcs --exclude-from=$scriptdir/git_update_sources.exclude -f /tmp/cache$dirwithsources2.tgz ."
						#cp -r $dirwithsources2/. $targetdirwithsources2
						tar c -I gzip --exclude-vcs --exclude-from=$scriptdir/git_update_sources.exclude -f /tmp/cache$dirwithsources2.tgz .
					fi
				fi
			fi

			if [[ -f /tmp/cache$dirwithsources2.tar.zst ]]; then
				echo `date +'%Y-%m-%d %H:%M:%S'`" Local zst cache found for src 2. We use it with: tar -I zstd -xf /tmp/cache$dirwithsources2.tar.zst --directory $targetdirwithsources2/"
				tar -I zstd -xf /tmp/cache$dirwithsources2.tar.zst --directory $targetdirwithsources2/
			else
				if [ -f /tmp/cache$dirwithsources2.tgz ]; then
					echo `date +'%Y-%m-%d %H:%M:%S'`" Local tgz cache found for src 2. We use it with: tar -xzf /tmp/cache$dirwithsources2.tgz --directory $targetdirwithsources2/"
					tar -xzf /tmp/cache$dirwithsources2.tgz --directory $targetdirwithsources2/
				else
					# If both remote and local cache does not exists. Should not happen
                    echo `date +'%Y-%m-%d %H:%M:%S'`" Warning: Both remote and local cache does not exists. Should not happen (very slow on NFS)."
	                echo "cp -r $dirwithsources2/. $targetdirwithsources2"
    	            cp -r $dirwithsources2/. $targetdirwithsources2
    	        fi
            fi
		fi
	fi
	echo `date +'%Y-%m-%d %H:%M:%S'`" Check dirwithsources3=$dirwithsources3 targetdirwithsources3=$targetdirwithsources3"
	if [ -d $dirwithsources3 ]; then
		if [[ "x$targetdirwithsources3" != "x" ]]; then
			mkdir -p $targetdirwithsources3

			# Check local cache

			if [ -f "$dirwithsources3.tar.zst" ]; then
				datesource=`date -r $dirwithsources3.tar.zst +"%Y%m%d"`
			else
				datesource=0
			fi

			if [ -f "/tmp/cache$dirwithsources3.tar.zst" ]; then
				datecache=`date -r /tmp/cache$dirwithsources3.tar.zst +"%Y%m%d"`
			else
				if [ -f "/tmp/cache$dirwithsources3.tgz" ]; then
					datecache=`date -r /tmp/cache$dirwithsources3.tgz +"%Y%m%d"`
				else
					datecache=0
				fi
			fi

			datecachets=$(date -d "${datecache}" +%s)
			now=$(date +%s)
			datecacheage=$(( (now - datecachets) / 86400 ))

			echo `date +'%Y-%m-%d %H:%M:%S'`" datesource (archive on NFS dir)=$datesource - datecache (archive on local dir)=$datecache - age of datecache=$datecacheage"

			if [ $datecache -eq 0 -o $datesource -gt $datecache -o "$datecacheage" -gt 7 ]; then
				echo `date +'%Y-%m-%d %H:%M:%S'`" Local cache does not exists or is too old, we recreate local cache from NFS dir"
				mkdir -p "/tmp/cache$dirwithsources3"
				#echo "cp -r $dirwithsources3/. /tmp/cache$dirwithsources3"

				if [[ -f $dirwithsources3.tar.zst ]]; then
					# Archive file available into the NFS remote directory /home/admin/wwwroot/dolibarr_documents/sellyoursaas/git, so we copy it locally into /tmp/...
					echo "cp $dirwithsources3.tar.zst  /tmp/cache$dirwithsources3.tar.zst"
					cp $dirwithsources3.tar.zst  /tmp/cache$dirwithsources3.tar.zst
				else
					if [ -f $dirwithsources3.tgz ]; then
						echo "cp $dirwithsources3.tgz  /tmp/cache$dirwithsources3.tgz"
						cp $dirwithsources3.tgz  /tmp/cache$dirwithsources3.tgz
					else
						cd $dirwithsources3/.
						echo "tar c -I gzip --exclude-vcs --exclude-from=$scriptdir/git_update_sources.exclude -f /tmp/cache$dirwithsources3.tgz ."
						#cp -r $dirwithsources3/. $targetdirwithsources3
						tar c -I gzip --exclude-vcs --exclude-from=$scriptdir/git_update_sources.exclude -f /tmp/cache$dirwithsources3.tgz .
					fi
				fi
			fi

			if [[ -f /tmp/cache$dirwithsources3.tar.zst ]]; then
				echo `date +'%Y-%m-%d %H:%M:%S'`" Local zst cache found for src 3. We use it with: tar -I zstd -xf /tmp/cache$dirwithsources3.tar.zst --directory $targetdirwithsources3/"
				tar -I zstd -xf /tmp/cache$dirwithsources3.tar.zst --directory $targetdirwithsources3/
			else
				if [ -f /tmp/cache$dirwithsources3.tgz ]; then
					echo `date +'%Y-%m-%d %H:%M:%S'`" Local tgz cache found for src 3. We use it with: tar -xzf /tmp/cache$dirwithsources3.tgz --directory $targetdirwithsources3/"
					tar -xzf /tmp/cache$dirwithsources3.tgz --directory $targetdirwithsources3/
				else
					# If both remote and local cache does not exists. Should not happen
                    echo `date +'%Y-%m-%d %H:%M:%S'`" Warning: Both remote and local cache does not exists. Should not happen (very slow on NFS)."
	                echo "cp -r $dirwithsources3/. $targetdirwithsources3"
    	            cp -r $dirwithsources3/. $targetdirwithsources3
    	        fi
            fi
		fi
	fi

	echo `date +'%Y-%m-%d %H:%M:%S'`" Force permissions and owner on $targetdir/$osusername/$dbname"
	echo `date +'%Y-%m-%d %H:%M:%S'`" chown -R $osusername:$osusername $targetdir/$osusername/$dbname"
	chown $osusername:$osusername $targetdir/$osusername
	chown -R $osusername:$osusername $targetdir/$osusername/$dbname
	echo `date +'%Y-%m-%d %H:%M:%S'`" chmod -R go-rwxs $targetdir/$osusername/$dbname"
	chmod -R go-rwxs $targetdir/$osusername/$dbname
fi
}

undeploy_option_files() {
# Undeploy option files
if [[ "$mode" == "undeployoption" ]]; then
	echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Undeploy option files"

	echo `date +'%Y-%m-%d %H:%M:%S'`" Uninstall targetdirwithsources1=$targetdirwithsources1"
	if [[ "x$targetdirwithsources1" != "x" ]]; then
		dirtargetdirwithsources1=$(dirname $targetdirwithsources1)
		nametargetdirwithsources1=$(basename $dirtargetdirwithsources1)
		if [[ $nametargetdirwithsources1 == "custom" ]];
		then
			echo rm -r $targetdirwithsources1 2>/dev/null
			if [[ $testorconfirm == "confirm" ]]
			then
				rm -r $targetdirwithsources1 2>/dev/null
			fi
		else
			echo `date +'%Y-%m-%d %H:%M:%S'`" Target $targetdirwithsources1 isn't in custom directory so we do not delete"
		fi
	fi

	echo `date +'%Y-%m-%d %H:%M:%S'`" Uninstall targetdirwithsources2=$targetdirwithsources2"
	if [[ "x$targetdirwithsources2" != "x" ]]; then
		dirtargetdirwithsources2=$(dirname $targetdirwithsources2)
		nametargetdirwithsources2=$(basename $dirtargetdirwithsources2)
		if [[ $nametargetdirwithsources2 == "custom" ]];
		then
			echo rm -r $targetdirwithsources2 2>/dev/null
			if [[ $testorconfirm == "confirm" ]]
			then
				rm -r $targetdirwithsources2 2>/dev/null
			fi
		else
			echo `date +'%Y-%m-%d %H:%M:%S'`" Target $targetdirwithsources2 isn't in custom directory so we do not delete"
		fi
	fi

	echo `date +'%Y-%m-%d %H:%M:%S'`" Uninstall targetdirwithsources3=$targetdirwithsources3"
	if [[ "x$targetdirwithsources3" != "x" ]]; then
		dirtargetdirwithsources3=$(dirname $targetdirwithsources3)
		nametargetdirwithsources3=$(basename $dirtargetdirwithsources3)
		if [[ $nametargetdirwithsources3 == "custom" ]];
		then
			echo rm -r $targetdirwithsources3 2>/dev/null
			if [[ $testorconfirm == "confirm" ]]
			then
				rm -r $targetdirwithsources3 2>/dev/null
			fi
		else
			echo `date +'%Y-%m-%d %H:%M:%S'`" Target $targetdirwithsources3 isn't in custom directory so we do not delete"
		fi
	fi
fi
}

undeploy_instance_config() {
# Undeploy config file

if [[ "$mode" == "undeploy" || "$mode" == "undeployall" ]]; then

	echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Undeploy config file $targetfileforconfig1"

	if [[ -s $targetfileforconfig1 ]]; then
		echo rm -f $targetfileforconfig1.undeployed 2>/dev/null
		echo mv $targetfileforconfig1 $targetfileforconfig1.undeployed
		if [[ $testorconfirm == "confirm" ]]
		then
			rm -f $targetfileforconfig1.undeployed 2>/dev/null
			mv $targetfileforconfig1 $targetfileforconfig1.undeployed
		fi
	else
		echo File $targetfileforconfig1 was already removed/archived
	fi
fi
}

deploy_instance_config() {
# Deploy config file

if [[ "$mode" == "deploy" || "$mode" == "deployall" ]]; then

	echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Deploy config file"

	if [[ $targetfileforconfig1 == "-" ]]
	then
		echo No config file to deploy for this service
	else
		mkdir -p `dirname $targetfileforconfig1`

		if [[ -s $targetfileforconfig1 ]]; then
			cat $targetfileforconfig1 | grep "$dbname" 2>&1
			notfound=$?
			echo notfound=$notfound
			if [[ $notfound == 1 ]]; then
				echo File $targetfileforconfig1 already exists but content does not include database param. We recreate file.
				echo "rm $targetfileforconfig1"
				if [[ $testorconfirm == "confirm" ]]
				then
					rm -f $targetfileforconfig1
				fi
				echo "cp $fileforconfig1 $targetfileforconfig1"
				if [[ $testorconfirm == "confirm" ]]
				then
					cp $fileforconfig1 $targetfileforconfig1
				fi
			else
				echo File $targetfileforconfig1 already exists and content includes database parameters. We change nothing.
			fi
		else
			echo "cp $fileforconfig1 $targetfileforconfig1"
			if [[ $testorconfirm == "confirm" ]]
			then
				cp $fileforconfig1 $targetfileforconfig1
			fi
		fi
		chown -R $osusername:$osusername $targetfileforconfig1
		chmod -R go-rwx $targetfileforconfig1
		chmod -R g-s $targetfileforconfig1
		chmod -R a-wx $targetfileforconfig1
	fi
fi
}

deploy_web_vhost() {
# Create/Disable Apache virtual host

if [[ "$mode" == "deploy" || "$mode" == "deployall" ]]; then

	export apacheconf="/etc/apache2/sellyoursaas-available/$fqn.conf"
	echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Create apache conf $apacheconf from $vhostfile"

	if [[ -s $apacheconf ]]
	then
		echo "Apache conf $apacheconf already exists, we delete it since it may be a file from an old instance with same name"
		rm -f $apacheconf
	fi

	echo "cat $vhostfile | sed -e 's/__webAppDomain__/$instancename.$domainname/g' | \
			  sed -e 's/__webAppAliases__/$instancename.$domainname/g' | \
			  sed -e 's/__webAppLogName__/$instancename/g' | \
              sed -e 's/__webSSLCertificateCRT__/$webSSLCertificateCRT/g' | \
              sed -e 's/__webSSLCertificateKEY__/$webSSLCertificateKEY/g' | \
              sed -e 's/__webSSLCertificateIntermediate__/$webSSLCertificateIntermediate/g' | \
			  sed -e 's/__webAdminEmail__/$EMAILFROM/g' | \
			  sed -e 's/__osUsername__/$osusername/g' | \
			  sed -e 's/__osGroupname__/$osusername/g' | \
			  sed -e 's;__osUserPath__;$targetdir/$osusername/$dbname;g' | \
			  sed -e 's;__VirtualHostHead__;$VIRTUALHOSTHEAD;g' | \
			  sed -e 's;__AllowOverride__;$ALLOWOVERRIDE;g' | \
			  sed -e 's;__IncludeFromContract__;$INCLUDEFROMCONTRACT;g' | \
			  sed -e 's;__SELLYOURSAAS_LOGIN_FOR_SUPPORT__;$SELLYOURSAAS_LOGIN_FOR_SUPPORT;g' | \
			  sed -e 's;#ErrorLog;$ErrorLog;g' | \
			  sed -e 's;__webMyAccount__;$SELLYOURSAAS_ACCOUNT_URL;g' | \
				sed -e 's;__phpversion__;$phpversion;g' | \
				sed -e 's;__fqn__;$fqn;g' | \
				sed -e 's;__instancename__;$instancename;g' | \
				sed -e 's;__localip__;$localip;g' | \
			  sed -e 's;__webAppPath__;$instancedir;g' > $apacheconf"
	cat $vhostfile | sed -e "s/__webAppDomain__/$instancename.$domainname/g" | \
			  sed -e "s/__webAppAliases__/$instancename.$domainname/g" | \
			  sed -e "s/__webAppLogName__/$instancename/g" | \
              sed -e "s/__webSSLCertificateCRT__/$webSSLCertificateCRT/g" | \
              sed -e "s/__webSSLCertificateKEY__/$webSSLCertificateKEY/g" | \
              sed -e "s/__webSSLCertificateIntermediate__/$webSSLCertificateIntermediate/g" | \
			  sed -e "s/__webAdminEmail__/$EMAILFROM/g" | \
			  sed -e "s/__osUsername__/$osusername/g" | \
			  sed -e "s/__osGroupname__/$osusername/g" | \
			  sed -e "s;__osUserPath__;$targetdir/$osusername/$dbname;g" | \
			  sed -e "s;__VirtualHostHead__;$VIRTUALHOSTHEADFORSED;g" | \
			  sed -e "s;__AllowOverride__;$ALLOWOVERRIDE;g" | \
			  sed -e "s;__IncludeFromContract__;$INCLUDEFROMCONTRACT;g" | \
			  sed -e "s;__SELLYOURSAAS_LOGIN_FOR_SUPPORT__;$SELLYOURSAAS_LOGIN_FOR_SUPPORT;g" | \
			  sed -e "s;#ErrorLog;$ErrorLog;g" | \
			  sed -e "s;__webMyAccount__;$SELLYOURSAAS_ACCOUNT_URL;g" | \
				sed -e "s;__phpversion__;$phpversion;g" | \
				sed -e "s;__fqn__;$fqn;g" | \
				sed -e "s;__instancename__;$instancename;g" | \
				sed -e "s;__localip__;$localip;g" | \
			  sed -e "s;__webAppPath__;$instancedir;g" > $apacheconf


	# Enable conf with ln
	echo Enable conf with ln -fs /etc/apache2/sellyoursaas-available/$fqn.conf /etc/apache2/sellyoursaas-online
	ln -fs /etc/apache2/sellyoursaas-available/$fqn.conf /etc/apache2/sellyoursaas-online

	# Remove and recreate customurl
	rm -f /etc/apache2/sellyoursaas-available/$fqn.custom.conf
	rm -f /etc/apache2/sellyoursaas-online/$fqn.custom.conf
	if [[ "x$customurl" != "x" ]]; then

		echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Create apache conf $apacheconf from $vhostfile"

		export pathforcertifmaster="/home/admin/wwwroot/dolibarr_documents/sellyoursaas/crt"
		export pathforcertiflocal="/home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt"

		# Delete old custom conf file
		export apacheconf="/etc/apache2/sellyoursaas-available/$fqn.custom.conf"
		if [[ -s $apacheconf ]]
		then
			echo `date +'%Y-%m-%d %H:%M:%S'`" Apache conf $apacheconf already exists, we delete it since it may be a file from an old instance with same name"
			rm -f $apacheconf
		fi

		echo `date +'%Y-%m-%d %H:%M:%S'`" Check that SSL files for $fqn.custom exists and create link to generic certificate files if not"
		if [[ "x$CERTIFFORCUSTOMDOMAIN" != "x" ]]; then
			mkdir -p $pathforcertiflocal

			# If a name for a custom CERTIF stored on master was forced, we use this one as SSL certificate
			export webCustomSSLCertificateCRT=$CERTIFFORCUSTOMDOMAIN.crt
			export webCustomSSLCertificateKEY=$CERTIFFORCUSTOMDOMAIN.key
			export webCustomSSLCertificateIntermediate=$CERTIFFORCUSTOMDOMAIN-intermediate.crt

			if [[ ! -e $pathforcertiflocal/$webCustomSSLCertificateCRT ]]; then
				# If file or link does not exist
				echo `date +'%Y-%m-%d %H:%M:%S'`" cp -pn $pathforcertifmaster/$webCustomSSLCertificateCRT to $pathforcertiflocal/$webCustomSSLCertificateCRT"
				cp -pn $pathforcertifmaster/$webCustomSSLCertificateCRT $pathforcertiflocal/$webCustomSSLCertificateCRT
				# It is better to link to a bad certificate than linking to non existing file, so
				if [[ ! -e $pathforcertiflocal/$webCustomSSLCertificateCRT ]]; then
					echo "Previous cp not valid, so we create it from /etc/apache2/$webSSLCertificateCRT"
					echo "ln -fs /etc/apache2/$webSSLCertificateCRT $pathforcertiflocal/$webCustomSSLCertificateCRT"
					ln -fs /etc/apache2/$webSSLCertificateCRT $pathforcertiflocal/$webCustomSSLCertificateCRT
				fi
			fi
			if [[ ! -e $pathforcertiflocal/$webCustomSSLCertificateKEY ]]; then
				# If file or link does not exist
				echo `date +'%Y-%m-%d %H:%M:%S'`" cp -pn $pathforcertifmaster/$webCustomSSLCertificateKEY to $pathforcertiflocal/$webCustomSSLCertificateKEY"
				cp -pn $pathforcertifmaster/$webCustomSSLCertificateKEY $pathforcertiflocal/$webCustomSSLCertificateKEY
				# It is better to link to a bad certificate than linking to non existing file, so
				if [[ ! -e $pathforcertiflocal/$webCustomSSLCertificateKEY ]]; then
					echo "Previous cp not valid, so we create it from /etc/apache2/$webSSLCertificateKEY"
					echo "ln -fs /etc/apache2/$webSSLCertificateKEY $pathforcertiflocal/$webCustomSSLCertificateKEY"
					ln -fs /etc/apache2/$webSSLCertificateKEY $pathforcertiflocal/$webCustomSSLCertificateKEY
				fi
			fi
			if [[ ! -e $pathforcertiflocal/$webCustomSSLCertificateIntermediate ]]; then
				# If file or link does not exist
				echo `date +'%Y-%m-%d %H:%M:%S'`" cp -pn $pathforcertifmaster/$webCustomSSLCertificateIntermediate to $pathforcertiflocal/$webCustomSSLCertificateIntermediate"
				cp -pn $pathforcertifmaster/$webCustomSSLCertificateIntermediate $pathforcertiflocal/$webCustomSSLCertificateIntermediate
				# It is better to link to a bad certificate than linking to non existing file, so
				if [[ ! -e $pathforcertiflocal/$webCustomSSLCertificateIntermediate ]]; then
					echo "Previous cp not valid, so we recreate it from /etc/apache2/$webSSLCertificateIntermediate"
					echo "ln -fs /etc/apache2/$webSSLCertificateIntermediate $pathforcertiflocal/$webCustomSSLCertificateIntermediate"
					ln -fs /etc/apache2/$webSSLCertificateIntermediate $pathforcertiflocal/$webCustomSSLCertificateIntermediate
				fi
			fi

			echo `date +'%Y-%m-%d %H:%M:%S'`" chown -R admin:www-data $pathforcertiflocal/"
			chown -R admin:www-data $pathforcertiflocal/

			# Create also the link in /etc/apache2 for the case we use old virtual host using this file
			if [ -e $pathforcertiflocal/$webCustomSSLCertificateCRT -a ! -e /etc/apache2/$webCustomSSLCertificateCRT ]; then
				echo `date +'%Y-%m-%d %H:%M:%S'`" ln -fs $pathforcertiflocal/$webCustomSSLCertificateCRT /etc/apache2/$webCustomSSLCertificateCRT"
				ln -fs $pathforcertiflocal/$webCustomSSLCertificateCRT /etc/apache2/$webCustomSSLCertificateCRT
			fi
			if [ -e $pathforcertiflocal/$webCustomSSLCertificateKEY -a ! -e /etc/apache2/$webCustomSSLCertificateKEY ]; then
				echo `date +'%Y-%m-%d %H:%M:%S'`" ln -fs $pathforcertiflocal/$webCustomSSLCertificateKEY /etc/apache2/$webCustomSSLCertificateKEY"
				ln -fs $pathforcertiflocal/$webCustomSSLCertificateKEY /etc/apache2/$webCustomSSLCertificateKEY
			fi
			if [ -e $pathforcertiflocal/$webCustomSSLCertificateIntermediate -a ! -e /etc/apache2/$webCustomSSLCertificateIntermediate ]; then
				echo `date +'%Y-%m-%d %H:%M:%S'`" ln -fs $pathforcertiflocal/$webCustomSSLCertificateIntermediate /etc/apache2/$webCustomSSLCertificateIntermediate"
				ln -fs $pathforcertiflocal/$webCustomSSLCertificateIntermediate /etc/apache2/$webCustomSSLCertificateIntermediate
			fi
		else
			# No $CERTIFFORCUSTOMDOMAIN forced (no cert file was created initially), so we will generate one
			export domainnameorcustomurl=`echo $customurl | cut -d "." -f 1`

			# TODO We must create it using letsencrypt if not yet created. NOTE: This is done in action "rename" (suspen_unsuspend.sh), not sure we must also do it  on deploy.
			#if [[ ! -e /home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt/$fqn.crt ]]; then
					# Generate the letsencrypt certificate

					# certbot certonly -n -v --webroot -w $instancedir -d $customurl
					# create links

					# If links does not exists, we disable SSL
					#SSLON="Off"
			#fi

			if [[ ! -e /home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt/$fqn-custom.crt ]]; then
				# If custom cert not found, we fallback on the wildcard one for server (it will generate a warning, but it will works and not hangs !)
				export webCustomSSLCertificateCRT="/etc/apache2/$webSSLCertificateCRT"
				export webCustomSSLCertificateKEY="/etc/apache2/$webSSLCertificateKEY"
				export webCustomSSLCertificateIntermediate="/etc/apache2/$webSSLCertificateIntermediate"
				export CERTIFFORCUSTOMDOMAIN="with.sellyoursaas.com"
			else
				# We will use the custom cert file
				export webCustomSSLCertificateCRT=/home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt/$fqn-custom.crt
				export webCustomSSLCertificateKEY=/home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt/$fqn-custom.key
				export webCustomSSLCertificateIntermediate=/home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt/$fqn-custom-intermediate.crt
				export CERTIFFORCUSTOMDOMAIN="$fqn-custom"
			fi
			echo "We will use the certificate file webCustomSSLCertificateCRT=$webCustomSSLCertificateCRT (CERTIFFORCUSTOMDOMAIN=$CERTIFFORCUSTOMDOMAIN)"
		fi

		# If the certificate file is not found, we disable SSL
		if [[ ! -e /etc/apache2/$webCustomSSLCertificateCRT ]]; then
			SSLON="Off"
		else
			SSLON="On"
		fi

		echo "cat $vhostfile | sed -e 's/__webAppDomain__/$customurl/g' | \
				  sed -e 's/__webAppAliases__/$customurl/g' | \
				  sed -e 's/__webAppLogName__/$instancename/g' | \
                  sed -e 's/__webSSLCertificateCRT__/$webCustomSSLCertificateCRT/g' | \
                  sed -e 's/__webSSLCertificateKEY__/$webCustomSSLCertificateKEY/g' | \
                  sed -e 's/__webSSLCertificateIntermediate__/$webCustomSSLCertificateIntermediate/g' | \
				  sed -e 's/__webAdminEmail__/$EMAILFROM/g' | \
				  sed -e 's/__osUsername__/$osusername/g' | \
				  sed -e 's/__osGroupname__/$osusername/g' | \
				  sed -e 's;__osUserPath__;$targetdir/$osusername/$dbname;g' | \
				  sed -e 's;__VirtualHostHead__;$VIRTUALHOSTHEAD;g' | \
				  sed -e 's;__AllowOverride__;$ALLOWOVERRIDE;g' | \
				  sed -e 's;__IncludeFromContract__;$INCLUDEFROMCONTRACT;g' | \
				  sed -e 's;__SELLYOURSAAS_LOGIN_FOR_SUPPORT__;$SELLYOURSAAS_LOGIN_FOR_SUPPORT;g' | \
				  sed -e 's;#ErrorLog;$ErrorLog;g' | \
				  sed -e 's;__webMyAccount__;$SELLYOURSAAS_ACCOUNT_URL;g' | \
				  sed -e 's;__webAppPath__;$instancedir;g' | \
				  sed -e 's;__phpversion__;$phpversion;g' | \
				  sed -e 's;__fqn__;$fqn;g' | \
				  sed -e 's;__instancename__;$instancename;g' | \
				  sed -e 's;__localip__;$localip;g' | \
				  sed -e 's/with\.sellyoursaas\.com/$CERTIFFORCUSTOMDOMAIN/g' > $apacheconf"
		cat $vhostfile | sed -e "s/__webAppDomain__/$customurl/g" | \
				  sed -e "s/__webAppAliases__/$customurl/g" | \
				  sed -e "s/__webAppLogName__/$instancename/g" | \
                  sed -e "s/__webSSLCertificateCRT__/$webCustomSSLCertificateCRT/g" | \
                  sed -e "s/__webSSLCertificateKEY__/$webCustomSSLCertificateKEY/g" | \
                  sed -e "s/__webSSLCertificateIntermediate__/$webCustomSSLCertificateIntermediate/g" | \
				  sed -e "s/__webAdminEmail__/$EMAILFROM/g" | \
				  sed -e "s/__osUsername__/$osusername/g" | \
				  sed -e "s/__osGroupname__/$osusername/g" | \
				  sed -e "s;__osUserPath__;$targetdir/$osusername/$dbname;g" | \
				  sed -e "s;__VirtualHostHead__;$VIRTUALHOSTHEADFORSED;g" | \
				  sed -e "s;__AllowOverride__;$ALLOWOVERRIDE;g" | \
				  sed -e "s;__IncludeFromContract__;$INCLUDEFROMCONTRACT;g" | \
				  sed -e "s;__SELLYOURSAAS_LOGIN_FOR_SUPPORT__;$SELLYOURSAAS_LOGIN_FOR_SUPPORT;g" | \
				  sed -e "s;#ErrorLog;$ErrorLog;g" | \
				  sed -e "s;__webMyAccount__;$SELLYOURSAAS_ACCOUNT_URL;g" | \
				  sed -e "s;__webAppPath__;$instancedir;g" | \
				  sed -e "s;__phpversion__;$phpversion;g" | \
				  sed -e "s;__fqn__;$fqn;g" | \
				  sed -e "s;__instancename__;$instancename;g" | \
				  sed -e "s;__localip__;$localip;g" | \
				  sed -e "s/with\.sellyoursaas\.com/$CERTIFFORCUSTOMDOMAIN/g" > $apacheconf


		echo Enable conf with ln -fs /etc/apache2/sellyoursaas-available/$fqn.custom.conf /etc/apache2/sellyoursaas-online
		ln -fs /etc/apache2/sellyoursaas-available/$fqn.custom.conf /etc/apache2/sellyoursaas-online
	fi


	# Deploy also the php fpm pool file from the scripts/templates/osuxxx.template
	# A link will also be created into /etc/php/$phpversion/fpm/pool.d/sellyoursaas/$fqn.phpfpm.conf to this fpm pool file $fqn.conf
	export phpfpmconf="/etc/php/$phpversion/fpm/pool.d/sellyoursaas/$fqn.phpfpm.conf"
	export phpfpmservicename="sellyoursaas-php$phpversion-fpm-$fqn.service"
	export phpfpmservice="/etc/systemd/system/$phpfpmservicename"
	if [ -d /etc/php/$phpversion/fpm/pool.d/sellyoursaas ]; then
		echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Create php fpm conf $phpfpmconf from $fpmpoolfiletemplate"
		if [[ -s $phpfpmconf ]]
		then
			echo "Apache conf $phpfpmconf already exists, we delete it since it may be a file from an old instance with same name"
			rm -f $phpfpmconf
		fi

		echo "cat $fpmpoolfiletemplate | sed -e 's/__webAppDomain__/$instancename.$domainname/g' | \
				  sed -e 's/__webAppAliases__/$instancename.$domainname/g' | \
				  sed -e 's/__webAppLogName__/$instancename/g' | \
	              sed -e 's/__webSSLCertificateCRT__/$webSSLCertificateCRT/g' | \
	              sed -e 's/__webSSLCertificateKEY__/$webSSLCertificateKEY/g' | \
	              sed -e 's/__webSSLCertificateIntermediate__/$webSSLCertificateIntermediate/g' | \
				  sed -e 's/__webAdminEmail__/$EMAILFROM/g' | \
				  sed -e 's/__osUsername__/$osusername/g' | \
				  sed -e 's/__osGroupname__/$osusername/g' | \
				  sed -e 's;__osUserPath__;$targetdir/$osusername/$dbname;g' | \
				  sed -e 's;__VirtualHostHead__;$VIRTUALHOSTHEAD;g' | \
				  sed -e 's;__AllowOverride__;$ALLOWOVERRIDE;g' | \
				  sed -e 's;__IncludeFromContract__;$INCLUDEFROMCONTRACT;g' | \
				  sed -e 's;__SELLYOURSAAS_LOGIN_FOR_SUPPORT__;$SELLYOURSAAS_LOGIN_FOR_SUPPORT;g' | \
				  sed -e 's;#ErrorLog;$ErrorLog;g' | \
				  sed -e 's;__webMyAccount__;$SELLYOURSAAS_ACCOUNT_URL;g' | \
				  sed -e 's;__phpversion__;$phpversion;g' | \
				  sed -e 's;__fqn__;$fqn;g' | \
				  sed -e 's;__instancename__;$instancename;g' | \
				  sed -e 's;__localip__;$localip;g' | \
				  sed -e 's;__webAppPath__;$instancedir;g' > $phpfpmconf"
		cat $fpmpoolfiletemplate | sed -e "s/__webAppDomain__/$instancename.$domainname/g" | \
				  sed -e "s/__webAppAliases__/$instancename.$domainname/g" | \
				  sed -e "s/__webAppLogName__/$instancename/g" | \
	              sed -e "s/__webSSLCertificateCRT__/$webSSLCertificateCRT/g" | \
	              sed -e "s/__webSSLCertificateKEY__/$webSSLCertificateKEY/g" | \
	              sed -e "s/__webSSLCertificateIntermediate__/$webSSLCertificateIntermediate/g" | \
				  sed -e "s/__webAdminEmail__/$EMAILFROM/g" | \
				  sed -e "s/__osUsername__/$osusername/g" | \
				  sed -e "s/__osGroupname__/$osusername/g" | \
				  sed -e "s;__osUserPath__;$targetdir/$osusername/$dbname;g" | \
				  sed -e "s;__VirtualHostHead__;$VIRTUALHOSTHEADFORSED;g" | \
				  sed -e "s;__AllowOverride__;$ALLOWOVERRIDE;g" | \
				  sed -e "s;__IncludeFromContract__;$INCLUDEFROMCONTRACT;g" | \
				  sed -e "s;__SELLYOURSAAS_LOGIN_FOR_SUPPORT__;$SELLYOURSAAS_LOGIN_FOR_SUPPORT;g" | \
				  sed -e "s;#ErrorLog;$ErrorLog;g" | \
				  sed -e "s;__webMyAccount__;$SELLYOURSAAS_ACCOUNT_URL;g" | \
				  sed -e "s;__phpversion__;$phpversion;g" | \
				  sed -e "s;__fqn__;$fqn;g" | \
				  sed -e "s;__instancename__;$instancename;g" | \
				  sed -e "s;__localip__;$localip;g" | \
				  sed -e "s;__webAppPath__;$instancedir;g" > $phpfpmconf

		echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Create php fpm service $phpfpmservice from $fpmservicefiletemplate"
		if [[ -s $phpfpmservice ]]
		then
			echo "Apache conf $phpfpmservice already exists, we delete it since it may be a file from an old instance with same name"
			rm -f $phpfpmservice
		fi

		echo "cat $fpmservicefiletemplate | sed -e 's/__webAppDomain__/$instancename.$domainname/g' | \
				  sed -e 's/__webAppAliases__/$instancename.$domainname/g' | \
				  sed -e 's/__webAppLogName__/$instancename/g' | \
	              sed -e 's/__webSSLCertificateCRT__/$webSSLCertificateCRT/g' | \
	              sed -e 's/__webSSLCertificateKEY__/$webSSLCertificateKEY/g' | \
	              sed -e 's/__webSSLCertificateIntermediate__/$webSSLCertificateIntermediate/g' | \
				  sed -e 's/__webAdminEmail__/$EMAILFROM/g' | \
				  sed -e 's/__osUsername__/$osusername/g' | \
				  sed -e 's/__osGroupname__/$osusername/g' | \
				  sed -e 's;__osUserPath__;$targetdir/$osusername/$dbname;g' | \
				  sed -e 's;__VirtualHostHead__;$VIRTUALHOSTHEAD;g' | \
				  sed -e 's;__AllowOverride__;$ALLOWOVERRIDE;g' | \
				  sed -e 's;__IncludeFromContract__;$INCLUDEFROMCONTRACT;g' | \
				  sed -e 's;__SELLYOURSAAS_LOGIN_FOR_SUPPORT__;$SELLYOURSAAS_LOGIN_FOR_SUPPORT;g' | \
				  sed -e 's;#ErrorLog;$ErrorLog;g' | \
				  sed -e 's;__webMyAccount__;$SELLYOURSAAS_ACCOUNT_URL;g' | \
				  sed -e 's;__phpversion__;$phpversion;g' | \
				  sed -e 's;__fqn__;$fqn;g' | \
				  sed -e 's;__instancename__;$instancename;g' | \
				  sed -e 's;__localip__;$localip;g' | \
				  sed -e 's;__webAppPath__;$instancedir;g' > $phpfpmservice"
		cat $fpmservicefiletemplate | sed -e "s/__webAppDomain__/$instancename.$domainname/g" | \
				  sed -e "s/__webAppAliases__/$instancename.$domainname/g" | \
				  sed -e "s/__webAppLogName__/$instancename/g" | \
	              sed -e "s/__webSSLCertificateCRT__/$webSSLCertificateCRT/g" | \
	              sed -e "s/__webSSLCertificateKEY__/$webSSLCertificateKEY/g" | \
	              sed -e "s/__webSSLCertificateIntermediate__/$webSSLCertificateIntermediate/g" | \
				  sed -e "s/__webAdminEmail__/$EMAILFROM/g" | \
				  sed -e "s/__osUsername__/$osusername/g" | \
				  sed -e "s/__osGroupname__/$osusername/g" | \
				  sed -e "s;__osUserPath__;$targetdir/$osusername/$dbname;g" | \
				  sed -e "s;__VirtualHostHead__;$VIRTUALHOSTHEADFORSED;g" | \
				  sed -e "s;__AllowOverride__;$ALLOWOVERRIDE;g" | \
				  sed -e "s;__IncludeFromContract__;$INCLUDEFROMCONTRACT;g" | \
				  sed -e "s;__SELLYOURSAAS_LOGIN_FOR_SUPPORT__;$SELLYOURSAAS_LOGIN_FOR_SUPPORT;g" | \
				  sed -e "s;#ErrorLog;$ErrorLog;g" | \
				  sed -e "s;__webMyAccount__;$SELLYOURSAAS_ACCOUNT_URL;g" | \
				  sed -e "s;__phpversion__;$phpversion;g" | \
				  sed -e "s;__fqn__;$fqn;g" | \
				  sed -e "s;__instancename__;$instancename;g" | \
				  sed -e "s;__localip__;$localip;g" | \
				  sed -e "s;__webAppPath__;$instancedir;g" > $phpfpmservice

		echo `date +'%Y-%m-%d %H:%M:%S'`" ***** php-fpm service created. We start $phpfpmservice service"
		systemctl daemon-reload
    systemctl enable $phpfpmservicename
    systemctl restart $phpfpmservicename
		if [[ "x$?" != "x0" ]]; then
			echo Error when starting $phpfpmservicename
			echo "Failed to deployall instance $instancename.$domainname with: Error when starting $phpfpmservicename" | mail -aFrom:$EMAILFROM -s "[Alert] Pb in deployment" $EMAILTO
			sleep 1		# add a delay after an php$phpversion-fpm reload
			exit 20
		fi
		sleep 1			# add a delay after an php$phpversion-fpm reload

	fi

	echo /usr/sbin/apache2ctl configtest
	/usr/sbin/apache2ctl configtest
	if [[ "x$?" != "x0" ]]; then
		echo Error when running apache2ctl configtest. We remove the new created virtual host /etc/apache2/sellyoursaas-online/$fqn...conf to hope to restore configtest ok.
		rm -f /etc/apache2/sellyoursaas-online/$fqn.conf
		rm -f /etc/apache2/sellyoursaas-online/$fqn.custom.conf
		rm -f /etc/apache2/sellyoursaas-online/$fqn.website*.conf
		echo "Failed to deployall instance $instancename.$domainname with: Error when running apache2ctl configtest" | mail -aFrom:$EMAILFROM -s "[Alert] Pb in deployment" $EMAILTO
		exit 19
	fi

	if [[ "x$apachereload" != "xnoapachereload" ]]; then
		echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Apache tasks finished. We can launch service apache2 reload."
		service apache2 reload
		if [[ "x$?" != "x0" ]]; then
			echo Error when running service apache2 reload to deploy instance $instancename.$domainname
			echo "Failed to deployall instance $instancename.$domainname with: Error when running service apache2 reload" | mail -aFrom:$EMAILFROM -s "[Alert] Pb in deployment" $EMAILTO
			sleep 1		# add a delay after an apache reload
			exit 20
		fi
		sleep 1			# add a delay after an apache reload
	else
		echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Apache tasks finished. But we do not reload apache2 now to reduce reloading."
	fi

fi
}

undeploy_web_vhost() {
if [[ "$mode" == "undeploy" || "$mode" == "undeployall" ]]; then

	export apacheconf="/etc/apache2/sellyoursaas-online/$fqn.conf"
	echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Remove apache conf $apacheconf"

	if [ -f $apacheconf ]; then

		echo Disable conf with a2dissite $fqn.conf
		#a2dissite $fqn.conf
		rm /etc/apache2/sellyoursaas-online/$fqn.conf

		echo Disable conf with a2dissite $fqn.custom.conf
		#a2dissite $fqn.conf
		rm /etc/apache2/sellyoursaas-online/$fqn.custom.conf

		echo Disable conf with a2dissite $fqn.website*.conf
		#a2dissite $fqn.conf
		rm /etc/apache2/sellyoursaas-online/$fqn.website*.conf

		echo Delete php fpm file $fqn.conf
		if [ -f /etc/apache2/sellyoursaas-fpm-pool.d/$fqn.conf ]; then
			rm /etc/apache2/sellyoursaas-fpm-pool.d/$fqn.conf
		fi

		/usr/sbin/apache2ctl configtest
		if [[ "x$?" != "x0" ]]; then
			echo Error when running apache2ctl configtest
			echo "Failed to undeploy or undeployall instance $instancename.$domainname with: Error when running apache2ctl configtest" | mail -aFrom:$EMAILFROM -s "[Alert] Pb in undeployment" $EMAILTO
			exit 21
		fi

		if [[ "x$apachereload" != "xnoapachereload" ]]; then
			echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Apache tasks finished. service apache2 reload."
			service apache2 reload
			if [[ "x$?" != "x0" ]]; then
				echo Error when running service apache2 reload to undeploy instance $instancename.$domainname
				echo "Failed to undeploy or undeployall instance $instancename.$domainname with: Error when running service apache2 reload" | mail -aFrom:$EMAILFROM -s "[Alert] Pb in undeployment" $EMAILTO
				#sleep 1   	# no delay added for undeployment
				exit 24
			fi
			#sleep 1		# no delay added for undeployment
		else
			echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Apache tasks finished. But we do not reload apache2 now to reduce reloading."
		fi
	else
		echo "Virtual host $apacheconf seems already disabled"
	fi
fi
}

undeploy_remove_os_user() {
# Delete os directory and user + group

if [[ "$mode" == "undeployall" ]]; then

	echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Delete user $osusername with home into $targetdir/$osusername and archive it into $archivedir"

	echo crontab -r -u $osusername
	crontab -r -u $osusername

	# Note: When we do this the home dir of $osusername was already archived by code few lines previously
	echo deluser --remove-home --backup --backup-to $archivedir/$osusername $osusername
	if [[ $testorconfirm == "confirm" ]]
	then
		deluser --remove-home --backup --backup-to $archivedir/$osusername $osusername
		chmod -R ug+r $archivedir/$osusername/*.bz2
	fi

	echo deluser --group $osusername
	if [[ $testorconfirm == "confirm" ]]
	then
		deluser --group $osusername
	fi

fi
}

deploy_ensure_cert_dir() {
# Create target directory /home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt if it does not exists
export pathforcertiflocal="/home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt"
if [[ ! -d $pathforcertiflocal ]]; then
	echo "Create cert directory with mkdir $pathforcertiflocal; chown admin:admin $pathforcertiflocal;"
	mkdir $pathforcertiflocal; chown admin:admin $pathforcertiflocal;
fi
}

deploy_rename_vhost() {
# Rename

if [[ "$mode" == "rename" ]]; then

	if [[ "$fqnold" != "-.-" ]] && [[ "$fqn" != "$fqnold" ]]; then
		echo `date +'%Y-%m-%d %H:%M:%S'`" ***** For instance in $targetdir/$osusername/$dbname, check if new virtual host $fqn exists"

		export apacheconf="/etc/apache2/sellyoursaas-online/$fqn.conf"
		if [ -f $apacheconf ]; then
			echo "Error failed to rename. New name is already used (found file /etc/apache2/sellyoursaas-online/$fqn.conf)."
			exit 80
		fi
	fi


	# TODO - Add DNS entry for $fqn ? Still required with wildcard DNS ?


	echo `date +'%Y-%m-%d %H:%M:%S'`" ***** For instance in $targetdir/$osusername/$dbname, create a new virtual name $fqn"

	echo mkdir -p $targetdir/$osusername/$dbname to be sure apache can create its error log file
	mkdir -p $targetdir/$osusername/$dbname

	# Delete old custom conf file
	export apacheconf="/etc/apache2/sellyoursaas-available/$fqn.conf"
	echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Create a new apache conf $apacheconf from $vhostfile"

	if [[ -s $apacheconf ]]
	then
		echo `date +'%Y-%m-%d %H:%M:%S'`" Apache conf $apacheconf already exists, we delete it since it may be a file from an old instance with same name"
		rm -f $apacheconf
	fi

	# Create virtual host for standard name (custom url may be created later)
	echo "cat $vhostfile | sed -e 's/__webAppDomain__/$instancename.$domainname/g' | \
			  sed -e 's/__webAppAliases__/$instancename.$domainname/g' | \
			  sed -e 's/__webAppLogName__/$instancename/g' | \
              sed -e 's;__webSSLCertificateCRT__;$webSSLCertificateCRT;g' | \
              sed -e 's;__webSSLCertificateKEY__;$webSSLCertificateKEY;g' | \
              sed -e 's;__webSSLCertificateIntermediate__;$webSSLCertificateIntermediate;g' | \
			  sed -e 's/__webAdminEmail__/$EMAILFROM/g' | \
			  sed -e 's/__osUsername__/$osusername/g' | \
			  sed -e 's/__osGroupname__/$osusername/g' | \
			  sed -e 's;__osUserPath__;$targetdir/$osusername/$dbname;g' | \
			  sed -e 's;__VirtualHostHead__;$VIRTUALHOSTHEAD;g' | \
			  sed -e 's;__AllowOverride__;$ALLOWOVERRIDE;g' | \
			  sed -e 's;__IncludeFromContract__;$INCLUDEFROMCONTRACT;g' | \
			  sed -e 's;__SELLYOURSAAS_LOGIN_FOR_SUPPORT__;$SELLYOURSAAS_LOGIN_FOR_SUPPORT;g' | \
			  sed -e 's;#ErrorLog;$ErrorLog;g' | \
			  sed -e 's;__webMyAccount__;$SELLYOURSAAS_ACCOUNT_URL;g' | \
				sed -e 's;__phpversion__;$phpversion;g' | \
				sed -e 's;__fqn__;$fqn;g' | \
				sed -e 's;__instancename__;$instancename;g' | \
				sed -e 's;__localip__;$localip;g' | \
		  sed -e 's;__webAppPath__;$instancedir;g' > $apacheconf"
	cat $vhostfile | sed -e "s/__webAppDomain__/$instancename.$domainname/g" | \
			  sed -e "s/__webAppAliases__/$instancename.$domainname/g" | \
			  sed -e "s/__webAppLogName__/$instancename/g" | \
              sed -e "s;__webSSLCertificateCRT__;$webSSLCertificateCRT;g" | \
              sed -e "s;__webSSLCertificateKEY__;$webSSLCertificateKEY;g" | \
              sed -e "s;__webSSLCertificateIntermediate__;$webSSLCertificateIntermediate;g" | \
			  sed -e "s/__webAdminEmail__/$EMAILFROM/g" | \
			  sed -e "s/__osUsername__/$osusername/g" | \
			  sed -e "s/__osGroupname__/$osusername/g" | \
			  sed -e "s;__osUserPath__;$targetdir/$osusername/$dbname;g" | \
			  sed -e "s;__VirtualHostHead__;$VIRTUALHOSTHEADFORSED;g" | \
			  sed -e "s;__AllowOverride__;$ALLOWOVERRIDE;g" | \
			  sed -e "s;__IncludeFromContract__;$INCLUDEFROMCONTRACT;g" | \
			  sed -e "s;__SELLYOURSAAS_LOGIN_FOR_SUPPORT__;$SELLYOURSAAS_LOGIN_FOR_SUPPORT;g" | \
			  sed -e "s;#ErrorLog;$ErrorLog;g" | \
			  sed -e "s;__webMyAccount__;$SELLYOURSAAS_ACCOUNT_URL;g" | \
				sed -e "s;__phpversion__;$phpversion;g" | \
				sed -e "s;__fqn__;$fqn;g" | \
				sed -e "s;__instancename__;$instancename;g" | \
				sed -e "s;__localip__;$localip;g" | \
			  sed -e "s;__webAppPath__;$instancedir;g" > $apacheconf


	#echo Enable conf with a2ensite $fqn.conf
	#a2ensite $fqn.conf
	echo Enable conf with ln -fs /etc/apache2/sellyoursaas-available/$fqn.conf /etc/apache2/sellyoursaas-online
	ln -fs /etc/apache2/sellyoursaas-available/$fqn.conf /etc/apache2/sellyoursaas-online


	# Remove and recreate customurl
	rm -f /etc/apache2/sellyoursaas-available/$fqn.custom.conf
	rm -f /etc/apache2/sellyoursaas-online/$fqn.custom.conf
	if [[ "x$customurl" != "x" ]]; then
		echo `date +'%Y-%m-%d %H:%M:%S'`" ***** For instance in $targetdir/$osusername/$dbname and mode=rename, we will create a new custom virtual name $fqn.custom"

		export pathforcertifmaster="/home/admin/wwwroot/dolibarr_documents/sellyoursaas/crt"
		export pathforcertiflocal="/home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt"

		echo `date +'%Y-%m-%d %H:%M:%S'`" Check that SSL files for $fqn.custom exists and create them if not (CERTIFFORCUSTOMDOMAIN=$CERTIFFORCUSTOMDOMAIN)"
		if [[ "x$CERTIFFORCUSTOMDOMAIN" != "x" ]]; then
			# If a name for a custom CERTIF stored on master was forced, we use this one as SSL certificate
			export webCustomSSLCertificateCRT=$CERTIFFORCUSTOMDOMAIN.crt
			export webCustomSSLCertificateKEY=$CERTIFFORCUSTOMDOMAIN.key
			export webCustomSSLCertificateIntermediate=$CERTIFFORCUSTOMDOMAIN-intermediate.crt

			if [[ ! -e $pathforcertiflocal/$webCustomSSLCertificateCRT ]]; then
				# If file or link does not exist
				echo `date +'%Y-%m-%d %H:%M:%S'`" Copy file $pathforcertifmaster/$webCustomSSLCertificateCRT to $pathforcertiflocal/$webCustomSSLCertificateCRT"
				cp -pn $pathforcertifmaster/$webCustomSSLCertificateCRT $pathforcertiflocal/$webCustomSSLCertificateCRT
				# It is better to link to a bad certificate than linking to non existing file, so
				if [[ ! -e $pathforcertiflocal/$webCustomSSLCertificateCRT ]]; then
					echo "Previous cp not valid, so we create it from /etc/apache2/$webSSLCertificateCRT"
					echo "ln -fs /etc/apache2/$webSSLCertificateCRT $pathforcertiflocal/$webCustomSSLCertificateCRT"
					ln -fs /etc/apache2/$webSSLCertificateCRT $pathforcertiflocal/$webCustomSSLCertificateCRT
				fi
			fi
			if [[ ! -e $pathforcertiflocal/$webCustomSSLCertificateKEY ]]; then
				# If file or link does not exist
				echo `date +'%Y-%m-%d %H:%M:%S'`" Copy file $pathforcertifmaster/$webCustomSSLCertificateKEY to $pathforcertiflocal/$webCustomSSLCertificateKEY"
				cp -pn $pathforcertifmaster/$webCustomSSLCertificateKEY $pathforcertiflocal/$webCustomSSLCertificateKEY
				# It is better to link to a bad certificate than linking to non existing file, so
				if [[ ! -e $pathforcertiflocal/$webCustomSSLCertificateKEY ]]; then
					echo "Previous cp not valid, so we create it from /etc/apache2/$webSSLCertificateKEY"
					echo "ln -fs /etc/apache2/$webSSLCertificateKEY $pathforcertiflocal/$webCustomSSLCertificateKEY"
					ln -fs /etc/apache2/$webSSLCertificateKEY $pathforcertiflocal/$webCustomSSLCertificateKEY
				fi
			fi
			if [[ ! -e $pathforcertiflocal/$webCustomSSLCertificateIntermediate ]]; then
				# If file or link does not exist
				echo `date +'%Y-%m-%d %H:%M:%S'`" Copy file $pathforcertifmaster/$webCustomSSLCertificateIntermediate to $pathforcertiflocal/$webCustomSSLCertificateIntermediate"
				cp -pn $pathforcertifmaster/$webCustomSSLCertificateIntermediate $pathforcertiflocal/$webCustomSSLCertificateIntermediate
				# It is better to link to a bad certificate than linking to non existing file, so
				if [[ ! -e $pathforcertiflocal/$webCustomSSLCertificateIntermediate ]]; then
					echo "Previous cp not valid, so we recreate it from /etc/apache2/$webSSLCertificateIntermediate"
					echo "ln -fs /etc/apache2/$webSSLCertificateIntermediate $pathforcertiflocal/$webCustomSSLCertificateIntermediate"
					ln -fs /etc/apache2/$webSSLCertificateIntermediate $pathforcertiflocal/$webCustomSSLCertificateIntermediate
				fi
			fi
		else
			# No $CERTIFFORCUSTOMDOMAIN forced (no cert file was created/uploaded initially), so we will generate one or reuse an already generated one
			export domainnameorcustomurl=`echo $customurl | cut -d "." -f 1`

			# We must create the custom CRT file using letsencrypt if not yet created
			if [[ ! -e /home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt/$fqn-custom.crt ]]; then
				# When we rename, it may be because we change abc.with... into def.with..., or
				# because we added a custom url.

				if [[ ! -d $instancedir$htdocsdir/.well-known ]]; then
                	echo "mkdir $instancedir$htdocsdir/.well-known"
                	mkdir $instancedir$htdocsdir/.well-known
                	echo "chown -h $osusername:$osusername $instancedir$htdocsdir/.well-known"
					# -h so a symbolic link set by the instance user is not followed (mkdir fails if it points to a file)
					chown -h $osusername:$osusername $instancedir$htdocsdir/.well-known
				fi

				if [[ ! -d $instancedir$htdocsdir/.well-known/acme-challenge ]]; then
                	echo "mkdir $instancedir$htdocsdir/.well-known/acme-challenge"
                	mkdir $instancedir$htdocsdir/.well-known/acme-challenge
                	echo "chown -h $osusername:$osusername $instancedir$htdocsdir/.well-known/acme-challenge"
					chown -h $osusername:$osusername $instancedir$htdocsdir/.well-known/acme-challenge
				fi


				# Must generate a temporary custom virtual host BEFORE calling letsencrypt so a server is on and certbot will be able to run
				# We use generic certificate, and we even try to disable SSL

				export pathforcertiflocal="/etc/apache2"
				export webCustomSSLCertificateCRT=$webSSLCertificateCRT
				export webCustomSSLCertificateKEY=$webSSLCertificateKEY
				export webCustomSSLCertificateIntermediate=$webSSLCertificateIntermediate
				export CERTIFFORCUSTOMDOMAIN="with.sellyoursaas.com"

				# We do not use SSL for this temporary virtual host
				SSLON="Off"

				# Delete old custom conf file
				export apacheconf="/etc/apache2/sellyoursaas-available/$fqn.custom.conf"
				echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Create a new temporary apache conf $apacheconf from $vhostfile"

				if [[ -s $apacheconf ]]
				then
					echo "Apache conf $apacheconf already exists, we delete it since it may be a file from an old instance with same name"
					rm -f $apacheconf
				fi

				echo "cat $vhostfile | sed -e 's/__webAppDomain__/$customurl/g' | \
						  sed -e 's/__webAppAliases__/$customurl/g' | \
						  sed -e 's/__webAppLogName__/$instancename/g' | \
		                  sed -e 's;/etc/apache2/__webSSLCertificateCRT__;$pathforcertiflocal/$webCustomSSLCertificateCRT;g' | \
		                  sed -e 's;/etc/apache2/__webSSLCertificateKEY__;$pathforcertiflocal/$webCustomSSLCertificateKEY;g' | \
		                  sed -e 's;/etc/apache2/__webSSLCertificateIntermediate__;$pathforcertiflocal/$webCustomSSLCertificateIntermediate;g' | \
						  sed -e 's/__webAdminEmail__/$EMAILFROM/g' | \
						  sed -e 's/__osUsername__/$osusername/g' | \
						  sed -e 's/__osGroupname__/$osusername/g' | \
						  sed -e 's;__osUserPath__;$targetdir/$osusername/$dbname;g' | \
						  sed -e 's;__VirtualHostHead__;$VIRTUALHOSTHEAD;g' | \
						  sed -e 's;__AllowOverride__;$ALLOWOVERRIDE;g' | \
						  sed -e 's;__IncludeFromContract__;$INCLUDEFROMCONTRACT;g' | \
						  sed -e 's;__SELLYOURSAAS_LOGIN_FOR_SUPPORT__;$SELLYOURSAAS_LOGIN_FOR_SUPPORT;g' | \
						  sed -e 's;#ErrorLog;$ErrorLog;g' | \
						  sed -e 's;__webMyAccount__;$SELLYOURSAAS_ACCOUNT_URL;g' | \
						  sed -e 's;__webAppPath__;$instancedir;g' | \
						  sed -e 's;__phpversion__;$phpversion;g' | \
						  sed -e 's;__fqn__;$fqn;g' | \
						  sed -e 's;__instancename__;$instancename;g' | \
						  sed -e 's;__localip__;$localip;g' | \
						  sed -e 's/with\.sellyoursaas\.com/$CERTIFFORCUSTOMDOMAIN/g' > $apacheconf"
				cat $vhostfile | sed -e "s/__webAppDomain__/$customurl/g" | \
						  sed -e "s/__webAppAliases__/$customurl/g" | \
						  sed -e "s/__webAppLogName__/$instancename/g" | \
		                  sed -e "s;/etc/apache2/__webSSLCertificateCRT__;$pathforcertiflocal/$webCustomSSLCertificateCRT;g" | \
		                  sed -e "s;/etc/apache2/__webSSLCertificateKEY__;$pathforcertiflocal/$webCustomSSLCertificateKEY;g" | \
		                  sed -e "s;/etc/apache2/__webSSLCertificateIntermediate__;$pathforcertiflocal/$webCustomSSLCertificateIntermediate;g" | \
						  sed -e "s/__webAdminEmail__/$EMAILFROM/g" | \
						  sed -e "s/__osUsername__/$osusername/g" | \
						  sed -e "s/__osGroupname__/$osusername/g" | \
						  sed -e "s/SSLEngine on/SSLEngine $SSLON/ig" | \
						  sed -e "s/SSLEngine off/SSLEngine $SSLON/ig" | \
						  sed -e "s/RewriteEngine on/RewriteEngine $SSLON/ig" | \
						  sed -e "s/RewriteEngine off/RewriteEngine $SSLON/ig" | \
						  sed -e "s;__osUserPath__;$targetdir/$osusername/$dbname;g" | \
						  sed -e "s;__VirtualHostHead__;$VIRTUALHOSTHEADFORSED;g" | \
						  sed -e "s;__AllowOverride__;$ALLOWOVERRIDE;g" | \
						  sed -e "s;__IncludeFromContract__;$INCLUDEFROMCONTRACT;g" | \
						  sed -e "s;__SELLYOURSAAS_LOGIN_FOR_SUPPORT__;$SELLYOURSAAS_LOGIN_FOR_SUPPORT;g" | \
						  sed -e "s;#ErrorLog;$ErrorLog;g" | \
						  sed -e "s;__webMyAccount__;$SELLYOURSAAS_ACCOUNT_URL;g" | \
						  sed -e "s;__phpversion__;$phpversion;g" | \
						  sed -e "s;__fqn__;$fqn;g" | \
						  sed -e "s;__instancename__;$instancename;g" | \
						  sed -e "s;__localip__;$localip;g" | \
						  sed -e "s;__webAppPath__;$instancedir;g" | \
						  sed -e "s/with\.sellyoursaas\.com/$CERTIFFORCUSTOMDOMAIN/g" > $apacheconf


				#echo Enable conf with a2ensite $fqn.custom.conf
				#a2ensite $fqn.custom.conf
				echo Enable conf with ln -fs /etc/apache2/sellyoursaas-available/$fqn.custom.conf /etc/apache2/sellyoursaas-online
				ln -fs /etc/apache2/sellyoursaas-available/$fqn.custom.conf /etc/apache2/sellyoursaas-online


				echo /usr/sbin/apache2ctl configtest
				/usr/sbin/apache2ctl configtest
				if [[ "x$?" != "x0" ]]; then
					echo Error when running apache2ctl configtest
					echo "Failed to rename instance $instancename.$domainname with: Error when running apache2ctl configtest" | mail -aFrom:$EMAILFROM -s "[Alert] Pb in rename" $EMAILTO
					sleep 1
					exit 9
				fi

				echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Temporary virtual host ready, service apache2 reload."
				service apache2 reload
				if [[ "x$?" != "x0" ]]; then
					echo Error when running service apache2 reload
					echo "Failed to rename instance $instancename.$domainname with: Error when running service apache2 reload" | mail -aFrom:$EMAILFROM -s "[Alert] Pb in rename" $EMAILTO
					sleep 1
					exit 20
				else
					sleep 1
				fi

				# Generate the letsencrypt certificate
                echo `date +'%Y-%m-%d %H:%M:%S'`" Generate letsencrypt certificate for a custom URL";
                echo "certbot certonly -n -v --webroot -w $instancedir$htdocsdir -d $customurl"
                certbot certonly -n -v --webroot -w $instancedir$htdocsdir -d $customurl

				# Test result of the certbot
				certbotresult=$?

				# Vérify return code and show appropriate message
				if [ $certbotresult -eq 0 ]; then
					echo "certbot command seems to succeed"
				else
					echo "certbot command seems to failed"
				fi

                # Create links
				if [[ -e /etc/letsencrypt/live/$customurl/cert.pem ]]; then
					echo "Date of the cert file cert.pem is..."
					ls -l "/etc/letsencrypt/live/$customurl/cert.pem"

					echo `date +'%Y-%m-%d %H:%M:%S'`" Link of generated cert file for custom url"
					echo "Link certificate for the virtualhost of the custom url with
						ln -fs /etc/letsencrypt/live/$customurl/privkey.pem /home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt/$fqn-custom.key
						ln -fs /etc/letsencrypt/live/$customurl/cert.pem /home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt/$fqn-custom.crt
						ln -fs /etc/letsencrypt/live/$customurl/fullchain.pem /home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt/$fqn-custom-intermediate.crt
					"
					ln -fs /etc/letsencrypt/live/$customurl/privkey.pem /home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt/$fqn-custom.key
					ln -fs /etc/letsencrypt/live/$customurl/cert.pem /home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt/$fqn-custom.crt
					ln -fs /etc/letsencrypt/live/$customurl/fullchain.pem /home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt/$fqn-custom-intermediate.crt
				else
					echo `date +'%Y-%m-%d %H:%M:%S'`" File /etc/letsencrypt/live/$customurl/cert.pem generated by certbot was not found (should not happen if certbot was not launched in dry-run)"
				fi
			fi

			if [[ ! -e "/home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt/$fqn-custom.crt" ]]; then
				# If custom cert not found, we fallback on the wildcard one for server (it will generate a warning, but it will works and not hangs !)
				export pathforcertiflocal="/etc/apache2"
				export webCustomSSLCertificateCRT=$webSSLCertificateCRT
				export webCustomSSLCertificateKEY=$webSSLCertificateKEY
				export webCustomSSLCertificateIntermediate=$webSSLCertificateIntermediate
				export CERTIFFORCUSTOMDOMAIN="with.sellyoursaas.com"
			else
				# We will use the custom cert file
				export pathforcertiflocal="/home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt"
				export webCustomSSLCertificateCRT="$fqn-custom.crt"
				export webCustomSSLCertificateKEY="$fqn-custom.key"
				export webCustomSSLCertificateIntermediate="$fqn-custom-intermediate.crt"
				export CERTIFFORCUSTOMDOMAIN="$fqn-custom"
			fi
			echo "We will use the certificate file webCustomSSLCertificateCRT=$pathforcertiflocal/$webCustomSSLCertificateCRT (CERTIFFORCUSTOMDOMAIN=$CERTIFFORCUSTOMDOMAIN)"
		fi


		# If the certificate file is not found, we disable SSL
		if [[ ! -e "$pathforcertiflocal/$webCustomSSLCertificateCRT" ]]; then
			SSLON="Off"
		else
			SSLON="On"
		fi

		export apacheconf="/etc/apache2/sellyoursaas-available/$fqn.custom.conf"
		echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Create final apache conf $apacheconf from $vhostfile"

		if [[ -s $apacheconf ]]
		then
			echo "Apache conf $apacheconf already exists, we delete it since it may be a file from an old instance with same name"
			rm -f $apacheconf
		fi

		echo "cat $vhostfile | sed -e 's/__webAppDomain__/$customurl/g' | \
				  sed -e 's/__webAppAliases__/$customurl/g' | \
				  sed -e 's/__webAppLogName__/$instancename/g' | \
                  sed -e 's;/etc/apache2/__webSSLCertificateCRT__;$pathforcertiflocal/$webCustomSSLCertificateCRT;g' | \
                  sed -e 's;/etc/apache2/__webSSLCertificateKEY__;$pathforcertiflocal/$webCustomSSLCertificateKEY;g' | \
                  sed -e 's;/etc/apache2/__webSSLCertificateIntermediate__;$pathforcertiflocal/$webCustomSSLCertificateIntermediate;g' | \
				  sed -e 's/__webAdminEmail__/$EMAILFROM/g' | \
				  sed -e 's/__osUsername__/$osusername/g' | \
				  sed -e 's/__osGroupname__/$osusername/g' | \
				  sed -e 's;__osUserPath__;$targetdir/$osusername/$dbname;g' | \
				  sed -e 's;__VirtualHostHead__;$VIRTUALHOSTHEAD;g' | \
				  sed -e 's;__AllowOverride__;$ALLOWOVERRIDE;g' | \
				  sed -e 's;__IncludeFromContract__;$INCLUDEFROMCONTRACT;g' | \
				  sed -e 's;__SELLYOURSAAS_LOGIN_FOR_SUPPORT__;$SELLYOURSAAS_LOGIN_FOR_SUPPORT;g' | \
				  sed -e 's;#ErrorLog;$ErrorLog;g' | \
				  sed -e 's;__webMyAccount__;$SELLYOURSAAS_ACCOUNT_URL;g' | \
				  sed -e 's;__webAppPath__;$instancedir;g' | \
				  sed -e 's;__phpversion__;$phpversion;g' | \
				  sed -e 's;__fqn__;$fqn;g' | \
				  sed -e 's;__instancename__;$instancename;g' | \
				  sed -e 's;__localip__;$localip;g' | \
				  sed -e 's/with\.sellyoursaas\.com/$CERTIFFORCUSTOMDOMAIN/g' > $apacheconf"
		cat $vhostfile | sed -e "s/__webAppDomain__/$customurl/g" | \
				  sed -e "s/__webAppAliases__/$customurl/g" | \
				  sed -e "s/__webAppLogName__/$instancename/g" | \
                  sed -e "s;/etc/apache2/__webSSLCertificateCRT__;$pathforcertiflocal/$webCustomSSLCertificateCRT;g" | \
                  sed -e "s;/etc/apache2/__webSSLCertificateKEY__;$pathforcertiflocal/$webCustomSSLCertificateKEY;g" | \
                  sed -e "s;/etc/apache2/__webSSLCertificateIntermediate__;$pathforcertiflocal/$webCustomSSLCertificateIntermediate;g" | \
				  sed -e "s/__webAdminEmail__/$EMAILFROM/g" | \
				  sed -e "s/__osUsername__/$osusername/g" | \
				  sed -e "s/__osGroupname__/$osusername/g" | \
				  sed -e "s/SSLEngine on/SSLEngine $SSLON/ig" | \
				  sed -e "s/SSLEngine off/SSLEngine $SSLON/ig" | \
				  sed -e "s/RewriteEngine on/RewriteEngine $SSLON/ig" | \
				  sed -e "s/RewriteEngine off/RewriteEngine $SSLON/ig" | \
				  sed -e "s;__osUserPath__;$targetdir/$osusername/$dbname;g" | \
				  sed -e "s;__VirtualHostHead__;$VIRTUALHOSTHEADFORSED;g" | \
				  sed -e "s;__AllowOverride__;$ALLOWOVERRIDE;g" | \
				  sed -e "s;__IncludeFromContract__;$INCLUDEFROMCONTRACT;g" | \
				  sed -e "s;__SELLYOURSAAS_LOGIN_FOR_SUPPORT__;$SELLYOURSAAS_LOGIN_FOR_SUPPORT;g" | \
				  sed -e "s;#ErrorLog;$ErrorLog;g" | \
				  sed -e "s;__webMyAccount__;$SELLYOURSAAS_ACCOUNT_URL;g" | \
				  sed -e "s;__phpversion__;$phpversion;g" | \
				  sed -e "s;__fqn__;$fqn;g" | \
				  sed -e "s;__instancename__;$instancename;g" | \
				  sed -e "s;__localip__;$localip;g" | \
				  sed -e "s;__webAppPath__;$instancedir;g" | \
				  sed -e "s/with\.sellyoursaas\.com/$CERTIFFORCUSTOMDOMAIN/g" > $apacheconf


		#echo Enable conf with a2ensite $fqn.custom.conf
		#a2ensite $fqn.custom.conf
		echo Enable conf with ln -fs /etc/apache2/sellyoursaas-available/$fqn.custom.conf /etc/apache2/sellyoursaas-online
		ln -fs /etc/apache2/sellyoursaas-available/$fqn.custom.conf /etc/apache2/sellyoursaas-online

	fi



	echo /usr/sbin/apache2ctl configtest
	/usr/sbin/apache2ctl configtest
	if [[ "x$?" != "x0" ]]; then
		echo Error when running apache2ctl configtest
		echo "Failed to rename instance $instancename.$domainname with: Error when running apache2ctl configtest" | mail -aFrom:$EMAILFROM -s "[Alert] Pb in rename" $EMAILTO
		sleep 1
		exit 9
	fi

	if [[ "x$apachereload" != "xnoapachereload" ]]; then
		echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Apache tasks finished. service apache2 reload."
		service apache2 reload
		if [[ "x$?" != "x0" ]]; then
			echo Error when running service apache2 reload
			echo "Failed to rename instance $instancename.$domainname with: Error when running service apache2 reload" | mail -aFrom:$EMAILFROM -s "[Alert] Pb in rename" $EMAILTO
			sleep 1
			exit 20
		else
			sleep 1
		fi
	else
		echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Apache tasks finished. But we do not reload apache2 now to reduce reloading."
	fi


	# If we rename instance
	if [[ "$fqnold" != "-.-" ]] && [[ "$fqn" != "$fqnold" ]]; then
		echo `date +'%Y-%m-%d %H:%M:%S'`" ***** For instance in $targetdir/$osusername/$dbname, delete old virtual name $fqnold"

		export apacheconf="/etc/apache2/sellyoursaas-online/$fqnold.conf"
		echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Remove apache conf $apacheconf"

		if [ -f $apacheconf ]; then

			echo Disable conf with a2dissite $fqnold.conf
			#a2dissite $fqn.conf
			rm -f /etc/apache2/sellyoursaas-online/$fqnold.conf
			rm -f /etc/apache2/sellyoursaas-online/$fqnold.custom.conf

			/usr/sbin/apache2ctl configtest
			if [[ "x$?" != "x0" ]]; then
				echo Error when running apache2ctl configtest
				echo "Failed to delete virtual host with old name instance $instancenameold.$domainnameold with: Error when running apache2ctl configtest" | mail -aFrom:$EMAILFROM -s "[Alert] Pb in rename" $EMAILTO
				sleep 1
				exit 3
			fi

			echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Apache tasks finished. service apache2 reload"
			service apache2 reload
			if [[ "x$?" != "x0" ]]; then
				echo Error when running service apache2 reload
				echo "Failed to delete virtual host with old name instance $instancenameold.$domainnameold with: Error when running service apache2 reload" | mail -aFrom:$EMAILFROM -s "[Alert] Pb in rename" $EMAILTO
				sleep 1
				exit 4
			#else
			#   A sleep is already don at end of script
			#	sleep 1
			fi
		else
			echo "Virtual host $apacheconf seems already disabled"
		fi

		# TODO
		# Remove DNS entry for $fqnold
	fi

fi
}

deploy_suspend_vhost() {
# Suspend
# 'suspend' = change virtual host with a page with a message 'Suspended' and disable cron
# 'suspendmaintenance' = change virtual host with a page with a message 'Offline' and keep cron alive
# 'suspendredirect' = change virtual host with a page with a message 'Offline', will also update the DNS entry

if [[ "$mode" == "suspend" || $mode == "suspendmaintenance" || $mode == "suspendredirect" ]]; then
	echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Suspend instance in $targetdir/$osusername/$dbname"

	# Will use the virtual host template file vhostHttps-sellyoursaas-suspended.template
	export vhostfiletouse=$vhostfilesuspended;
	if [[ $mode == "suspendmaintenance" || $mode == "suspendredirect" ]]; then
		# Will use the virtual host template file vhostHttps-sellyoursaas-maintenance.template that call the page maintenance.php
		# This page will make a redirect instead of showing a maintenance message if the message start with http...
		export vhostfiletouse=$vhostfilemaintenance;
	fi

	export apacheconf="/etc/apache2/sellyoursaas-available/$fqn.conf"
	echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Create a new suspended apache conf $apacheconf from $vhostfiletouse"

	if [[ -s $apacheconf ]]
	then
		echo "Apache conf $apacheconf already exists, we delete it since it may be a file from an old instance with same name"
		rm -f $apacheconf
	fi

	# Create virtual host for standard url (custom url may be created later)
	echo "cat $vhostfiletouse | sed -e 's/__webAppDomain__/$instancename.$domainname/g' | \
			  sed -e 's/__webAppAliases__/$instancename.$domainname/g' | \
			  sed -e 's/__webAppLogName__/$instancename/g' | \
              sed -e 's;__webSSLCertificateCRT__;$webSSLCertificateCRT;g' | \
              sed -e 's;__webSSLCertificateKEY__;$webSSLCertificateKEY;g' | \
              sed -e 's;__webSSLCertificateIntermediate__;$webSSLCertificateIntermediate;g' | \
			  sed -e 's/__webAdminEmail__/$EMAILFROM/g' | \
			  sed -e 's/__osUsername__/$osusername/g' | \
			  sed -e 's/__osGroupname__/$osusername/g' | \
			  sed -e 's;__osUserPath__;$targetdir/$osusername/$dbname;g' | \
			  sed -e 's;__VirtualHostHead__;$VIRTUALHOSTHEAD;g' | \
			  sed -e 's;__AllowOverride__;$ALLOWOVERRIDE;g' | \
			  sed -e 's;__IncludeFromContract__;$INCLUDEFROMCONTRACT;g' | \
			  sed -e 's;__SELLYOURSAAS_LOGIN_FOR_SUPPORT__;$SELLYOURSAAS_LOGIN_FOR_SUPPORT;g' | \
			  sed -e 's;#ErrorLog;$ErrorLog;g' | \
			  sed -e 's;__webMyAccount__;$SELLYOURSAAS_ACCOUNT_URL;g' | \
        sed -e 's;__phpversion__;$phpversion;g' | \
        sed -e 's;__fqn__;$fqn;g' | \
        sed -e 's;__instancename__;$instancename;g' | \
        sed -e 's;__localip__;$localip;g' | \
			  sed -e 's;__webAppPath__;$instancedir;g' > $apacheconf"
	cat $vhostfiletouse | sed -e "s/__webAppDomain__/$instancename.$domainname/g" | \
			  sed -e "s/__webAppAliases__/$instancename.$domainname/g" | \
			  sed -e "s/__webAppLogName__/$instancename/g" | \
              sed -e "s;__webSSLCertificateCRT__;$webSSLCertificateCRT;g" | \
              sed -e "s;__webSSLCertificateKEY__;$webSSLCertificateKEY;g" | \
              sed -e "s;__webSSLCertificateIntermediate__;$webSSLCertificateIntermediate;g" | \
			  sed -e "s/__webAdminEmail__/$EMAILFROM/g" | \
			  sed -e "s/__osUsername__/$osusername/g" | \
			  sed -e "s/__osGroupname__/$osusername/g" | \
			  sed -e "s;__osUserPath__;$targetdir/$osusername/$dbname;g" | \
			  sed -e "s;__VirtualHostHead__;$VIRTUALHOSTHEADFORSED;g" | \
			  sed -e "s;__AllowOverride__;$ALLOWOVERRIDE;g" | \
			  sed -e "s;__IncludeFromContract__;$INCLUDEFROMCONTRACT;g" | \
			  sed -e "s;__SELLYOURSAAS_LOGIN_FOR_SUPPORT__;$SELLYOURSAAS_LOGIN_FOR_SUPPORT;g" | \
			  sed -e "s;#ErrorLog;$ErrorLog;g" | \
			  sed -e "s;__webMyAccount__;$SELLYOURSAAS_ACCOUNT_URL;g" | \
        sed -e "s;__phpversion__;$phpversion;g" | \
        sed -e "s;__fqn__;$fqn;g" | \
        sed -e "s;__instancename__;$instancename;g" | \
        sed -e "s;__localip__;$localip;g" | \
			  sed -e "s;__webAppPath__;$instancedir;g" > $apacheconf


	# Enable conf with ln
	echo Enable conf with ln -fs /etc/apache2/sellyoursaas-available/$fqn.conf /etc/apache2/sellyoursaas-online
	ln -fs /etc/apache2/sellyoursaas-available/$fqn.conf /etc/apache2/sellyoursaas-online

	# We create also the virtual host for the custom url
	if [[ "x$customurl" != "x" ]]; then
		echo `date +'%Y-%m-%d %H:%M:%S'`" ***** For instance in $targetdir/$osusername/$dbname and mode=suspend..., we create also a new custom virtual file named $fqn.custom.conf"

        export pathforcertifmaster="/home/admin/wwwroot/dolibarr_documents/sellyoursaas/crt"
        export pathforcertiflocal="/home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt"

		echo `date +'%Y-%m-%d %H:%M:%S'`" Check that SSL files for $fqn.custom exists to reuse them (CERTIFFORCUSTOMDOMAIN=$CERTIFFORCUSTOMDOMAIN)"

        if [[ "x$CERTIFFORCUSTOMDOMAIN" != "x" ]]; then
                # If a name for a custom CERTIF stored on master was forced, we use this one as SSL certificate
                export webCustomSSLCertificateCRT=$CERTIFFORCUSTOMDOMAIN.crt
                export webCustomSSLCertificateKEY=$CERTIFFORCUSTOMDOMAIN.key
                export webCustomSSLCertificateIntermediate=$CERTIFFORCUSTOMDOMAIN-intermediate.crt

                if [[ ! -e $pathforcertiflocal/$webCustomSSLCertificateCRT ]]; then
                        # If file or link does not exist
                        echo `date +'%Y-%m-%d %H:%M:%S'`" cp -pn file $pathforcertifmaster/$webCustomSSLCertificateCRT to $pathforcertiflocal/$webCustomSSLCertificateCRT"
                        cp -pn $pathforcertifmaster/$webCustomSSLCertificateCRT $pathforcertiflocal/$webCustomSSLCertificateCRT
                        # It is better to link to a bad certificate than linking to non existing file, so
                        if [[ ! -e $pathforcertiflocal/$webCustomSSLCertificateCRT ]]; then
                                echo "Previous cp not valid, so we create it from /etc/apache2/$webSSLCertificateCRT"
                                echo "ln -fs /etc/apache2/$webSSLCertificateCRT $pathforcertiflocal/$webCustomSSLCertificateCRT"
                                ln -fs /etc/apache2/$webSSLCertificateCRT $pathforcertiflocal/$webCustomSSLCertificateCRT
                        fi
                fi
                if [[ ! -e $pathforcertiflocal/$webCustomSSLCertificateKEY ]]; then
                        # If file or link does not exist
                        echo `date +'%Y-%m-%d %H:%M:%S'`" cp -pn file $pathforcertifmaster/$webCustomSSLCertificateKEY to $pathforcertiflocal/$webCustomSSLCertificateKEY"
                        cp -pn $pathforcertifmaster/$webCustomSSLCertificateKEY $pathforcertiflocal/$webCustomSSLCertificateKEY
                        # It is better to link to a bad certificate than linking to non existing file, so
                        if [[ ! -e $pathforcertiflocal/$webCustomSSLCertificateKEY ]]; then
                                echo "Previous cp not valid, so we create it from /etc/apache2/$webSSLCertificateKEY"
                                echo "ln -fs /etc/apache2/$webSSLCertificateKEY $pathforcertiflocal/$webCustomSSLCertificateKEY"
                                ln -fs /etc/apache2/$webSSLCertificateKEY $pathforcertiflocal/$webCustomSSLCertificateKEY
                        fi
                fi
                if [[ ! -e $pathforcertiflocal/$webCustomSSLCertificateIntermediate ]]; then
                        # If file or link does not exist
                        echo `date +'%Y-%m-%d %H:%M:%S'`" cp -pn file $pathforcertifmaster/$webCustomSSLCertificateIntermediate to $pathforcertiflocal/$webCustomSSLCertificateIntermediate"
                        cp -pn $pathforcertifmaster/$webCustomSSLCertificateIntermediate $pathforcertiflocal/$webCustomSSLCertificateIntermediate
                        # It is better to link to a bad certificate than linking to non existing file, so
                        if [[ ! -e $pathforcertiflocal/$webCustomSSLCertificateIntermediate ]]; then
                                echo "Previous cp not valid, so we recreate it from /etc/apache2/$webSSLCertificateIntermediate"
                                echo "ln -fs /etc/apache2/$webSSLCertificateIntermediate $pathforcertiflocal/$webCustomSSLCertificateIntermediate"
                                ln -fs /etc/apache2/$webSSLCertificateIntermediate $pathforcertiflocal/$webCustomSSLCertificateIntermediate
                        fi
                fi
		else
			# No $CERTIFFORCUSTOMDOMAIN forced (no cert file was created initially), so we will use existing one or generic one
            export domainnameorcustomurl=`echo $customurl | cut -d "." -f 1`

			# We must create the custom CRT file using letsencrypt if not yet created
			# Canceled: When we suspend, there is no need to generate the cert for the custom URL. Cert should already exists if a custom url has been defined.

			if [[ ! -e /home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt/$fqn-custom.crt ]]; then
				# If custom cert not found, we fallback on the wildcard one for server (it will generate a warning, but it will works and not hangs !)
				export pathforcertiflocal="/etc/apache2"
				export webCustomSSLCertificateCRT=$webSSLCertificateCRT
				export webCustomSSLCertificateKEY=$webSSLCertificateKEY
				export webCustomSSLCertificateIntermediate=$webSSLCertificateIntermediate
				export CERTIFFORCUSTOMDOMAIN="with.sellyoursaas.com"
			else
				# We will use the custom cert file
				export pathforcertiflocal="/home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt"
				export webCustomSSLCertificateCRT="$fqn-custom.crt"
				export webCustomSSLCertificateKEY="$fqn-custom.key"
				export webCustomSSLCertificateIntermediate="$fqn-custom-intermediate.crt"
				export CERTIFFORCUSTOMDOMAIN="$fqn-custom"
			fi
			echo "We will use the certificate file webCustomSSLCertificateCRT=$pathforcertiflocal/$webCustomSSLCertificateCRT (CERTIFFORCUSTOMDOMAIN=$CERTIFFORCUSTOMDOMAIN)"
		fi


        # If the certificate file is not found, we disable SSL
        if [[ ! -e $webCustomSSLCertificateCRT ]]; then
			SSLON="Off"
        else
			SSLON="On"
        fi

        export apacheconf="/etc/apache2/sellyoursaas-available/$fqn.custom.conf"
        echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Create a new suspended apache custom conf $apacheconf from $vhostfiletouse"

		if [[ -s $apacheconf ]]
		then
			echo "Apache conf $apacheconf already exists, we delete it since it may be a file from an old instance with same name"
			rm -f $apacheconf
		fi

		echo "cat $vhostfiletouse | sed -e 's/__webAppDomain__/$customurl/g' | \
				  sed -e 's/__webAppAliases__/$customurl/g' | \
				  sed -e 's/__webAppLogName__/$instancename/g' | \
                  sed -e 's;/etc/apache2/__webSSLCertificateCRT__;$pathforcertiflocal/$webCustomSSLCertificateCRT;g' | \
                  sed -e 's;/etc/apache2/__webSSLCertificateKEY__;$pathforcertiflocal/$webCustomSSLCertificateKEY;g' | \
                  sed -e 's;/etc/apache2/__webSSLCertificateIntermediate__;$pathforcertiflocal/$webCustomSSLCertificateIntermediate;g' | \
				  sed -e 's/__webAdminEmail__/$EMAILFROM/g' | \
				  sed -e 's/__osUsername__/$osusername/g' | \
				  sed -e 's/__osGroupname__/$osusername/g' | \
				  sed -e 's;__osUserPath__;$targetdir/$osusername/$dbname;g' | \
				  sed -e 's;__VirtualHostHead__;$VIRTUALHOSTHEAD;g' | \
				  sed -e 's;__AllowOverride__;$ALLOWOVERRIDE;g' | \
				  sed -e 's;__IncludeFromContract__;$INCLUDEFROMCONTRACT;g' | \
				  sed -e 's;__SELLYOURSAAS_LOGIN_FOR_SUPPORT__;$SELLYOURSAAS_LOGIN_FOR_SUPPORT;g' | \
				  sed -e 's;__webMyAccount__;$SELLYOURSAAS_ACCOUNT_URL;g' | \
				  sed -e 's;__phpversion__;$phpversion;g' | \
				  sed -e 's;__fqn__;$fqn;g' | \
				  sed -e 's;__instancename__;$instancename;g' | \
				  sed -e 's;__localip__;$localip;g' | \
				  sed -e 's;__webAppPath__;$instancedir;g' | \
				  sed -e 's/with\.sellyoursaas\.com/$CERTIFFORCUSTOMDOMAIN/g' > $apacheconf"
		cat $vhostfiletouse | sed -e "s/__webAppDomain__/$customurl/g" | \
				  sed -e "s/__webAppAliases__/$customurl/g" | \
				  sed -e "s/__webAppLogName__/$instancename/g" | \
                  sed -e "s;/etc/apache2/__webSSLCertificateCRT__;$pathforcertiflocal/$webCustomSSLCertificateCRT;g" | \
                  sed -e "s;/etc/apache2/__webSSLCertificateKEY__;$pathforcertiflocal/$webCustomSSLCertificateKEY;g" | \
                  sed -e "s;/etc/apache2/__webSSLCertificateIntermediate__;$pathforcertiflocal/$webCustomSSLCertificateIntermediate;g" | \
				  sed -e "s/__webAdminEmail__/$EMAILFROM/g" | \
				  sed -e "s/__osUsername__/$osusername/g" | \
				  sed -e "s/__osGroupname__/$osusername/g" | \
				  sed -e "s;__osUserPath__;$targetdir/$osusername/$dbname;g" | \
				  sed -e "s;__VirtualHostHead__;$VIRTUALHOSTHEADFORSED;g" | \
			  	  sed -e "s;__AllowOverride__;$ALLOWOVERRIDE;g" | \
			  	  sed -e "s;__IncludeFromContract__;$INCLUDEFROMCONTRACT;g" | \
			  	  sed -e "s;__SELLYOURSAAS_LOGIN_FOR_SUPPORT__;$SELLYOURSAAS_LOGIN_FOR_SUPPORT;g" | \
				  sed -e "s;__webMyAccount__;$SELLYOURSAAS_ACCOUNT_URL;g" | \
				  sed -e "s;__phpversion__;$phpversion;g" | \
				  sed -e "s;__fqn__;$fqn;g" | \
				  sed -e "s;__instancename__;$instancename;g" | \
				  sed -e "s;__localip__;$localip;g" | \
				  sed -e "s;__webAppPath__;$instancedir;g" | \
				  sed -e "s/with\.sellyoursaas\.com/$CERTIFFORCUSTOMDOMAIN/g" > $apacheconf


		#echo Enable conf with a2ensite $fqn.custom.conf
		#a2ensite $fqn.custom.conf
		echo Enable conf with ln -fs /etc/apache2/sellyoursaas-available/$fqn.custom.conf /etc/apache2/sellyoursaas-online
		ln -fs /etc/apache2/sellyoursaas-available/$fqn.custom.conf /etc/apache2/sellyoursaas-online

	fi


	echo /usr/sbin/apache2ctl configtest
	/usr/sbin/apache2ctl configtest
	if [[ "x$?" != "x0" ]]; then
		echo Error when running apache2ctl configtest. We remove the new created virtual host /etc/apache2/sellyoursaas-online/$fqn...conf to hope to restore configtest ok.
		rm -f /etc/apache2/sellyoursaas-online/$fqn.conf
		rm -f /etc/apache2/sellyoursaas-online/$fqn.custom.conf
		#rm -f /etc/apache2/sellyoursaas-online/$fqn.website*.conf	# Not modified previously and removed just after
		echo "Failed to suspend instance $instancename.$domainname with: Error when running apache2ctl configtest" | mail -aFrom:$EMAILFROM -s "[Warning] Pb when suspending $instancename.$domainname" $EMAILTO
		sleep 1
		exit 5
	fi

	# Remove virtual host for public web sites by deleting links into sellyoursaas-enabled
	echo "Remove virtual host for possible virtual host for web sites"
	for fic in `ls /etc/apache2/sellyoursaas-online/$fqn.website-*.conf`
	do
		echo Delete conf with rm -f /etc/apache2/sellyoursaas-online/$fqn.website-*.conf
		rm -f /etc/apache2/sellyoursaas-online/$fqn.website-*.conf
	done


	if [[ "x$apachereload" != "xnoapachereload" ]]; then
		echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Apache tasks finished. service apache2 reload."
		service apache2 reload
		if [[ "x$?" != "x0" ]]; then
			echo Error when running service apache2 reload
			echo "Failed to suspend instance $instancename.$domainname with: Error when running service apache2 reload" | mail -aFrom:$EMAILFROM -s "[Warning] Pb when suspending $instancename.$domainname" $EMAILTO
			sleep 1
			exit 6
		#else
		#   A sleep is already done at end of script
		#	sleep 1
		fi
	else
		echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Apache tasks finished. But we do not reload apache2 now to reduce reloading."
	fi
fi
}

deploy_unsuspend_vhost() {
# Unsuspend. Can also be used to force recreation of Virtual host.

if [[ "$mode" == "unsuspend" ]]; then
	echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Unsuspend instance in $targetdir/$osusername/$dbname"

	export vhostfiletouse=$vhostfile;

	export apacheconf="/etc/apache2/sellyoursaas-available/$fqn.conf"
	echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Create a new apache conf $apacheconf from $vhostfiletouse"

	if [[ -s $apacheconf ]]
	then
		echo "Apache conf $apacheconf already exists, we delete it since it may be a file from an old instance with same name"
		rm -f $apacheconf
	fi

	# Create virtual host for standard url (custom url may be created later)
	echo "cat $vhostfiletouse | sed -e 's/__webAppDomain__/$instancename.$domainname/g' | \
			  sed -e 's/__webAppAliases__/$instancename.$domainname/g' | \
			  sed -e 's/__webAppLogName__/$instancename/g' | \
              sed -e 's;__webSSLCertificateCRT__;$webSSLCertificateCRT;g' | \
              sed -e 's;__webSSLCertificateKEY__;$webSSLCertificateKEY;g' | \
              sed -e 's;__webSSLCertificateIntermediate__;$webSSLCertificateIntermediate;g' | \
			  sed -e 's/__webAdminEmail__/$EMAILFROM/g' | \
			  sed -e 's/__osUsername__/$osusername/g' | \
			  sed -e 's/__osGroupname__/$osusername/g' | \
			  sed -e 's;__osUserPath__;$targetdir/$osusername/$dbname;g' | \
			  sed -e 's;__VirtualHostHead__;$VIRTUALHOSTHEAD;g' | \
			  sed -e 's;__AllowOverride__;$ALLOWOVERRIDE;g' | \
			  sed -e 's;__IncludeFromContract__;$INCLUDEFROMCONTRACT;g' | \
			  sed -e 's;__webMyAccount__;$SELLYOURSAAS_ACCOUNT_URL;g' | \
				  sed -e 's;__phpversion__;$phpversion;g' | \
				  sed -e 's;__fqn__;$fqn;g' | \
				  sed -e 's;__instancename__;$instancename;g' | \
				  sed -e 's;__localip__;$localip;g' | \
			  sed -e 's;__webAppPath__;$instancedir;g' > $apacheconf"
	cat $vhostfiletouse | sed -e "s/__webAppDomain__/$instancename.$domainname/g" | \
			  sed -e "s/__webAppAliases__/$instancename.$domainname/g" | \
			  sed -e "s/__webAppLogName__/$instancename/g" | \
              sed -e "s;__webSSLCertificateCRT__;$webSSLCertificateCRT;g" | \
              sed -e "s;__webSSLCertificateKEY__;$webSSLCertificateKEY;g" | \
              sed -e "s;__webSSLCertificateIntermediate__;$webSSLCertificateIntermediate;g" | \
			  sed -e "s/__webAdminEmail__/$EMAILFROM/g" | \
			  sed -e "s/__osUsername__/$osusername/g" | \
			  sed -e "s/__osGroupname__/$osusername/g" | \
			  sed -e "s;__osUserPath__;$targetdir/$osusername/$dbname;g" | \
			  sed -e "s;__VirtualHostHead__;$VIRTUALHOSTHEADFORSED;g" | \
			  sed -e "s;__AllowOverride__;$ALLOWOVERRIDE;g" | \
			  sed -e "s;__IncludeFromContract__;$INCLUDEFROMCONTRACT;g" | \
			  sed -e "s;__webMyAccount__;$SELLYOURSAAS_ACCOUNT_URL;g" | \
				  sed -e "s;__phpversion__;$phpversion;g" | \
				  sed -e "s;__fqn__;$fqn;g" | \
				  sed -e "s;__instancename__;$instancename;g" | \
				  sed -e "s;__localip__;$localip;g" | \
			  sed -e "s;__webAppPath__;$instancedir;g" > $apacheconf


	# Enable conf with ln
	echo Enable conf with ln -fs /etc/apache2/sellyoursaas-available/$fqn.conf /etc/apache2/sellyoursaas-online
	ln -fs /etc/apache2/sellyoursaas-available/$fqn.conf /etc/apache2/sellyoursaas-online

	# We create the virtual host for the custom url
	if [[ "x$customurl" != "x" ]]; then
		echo `date +'%Y-%m-%d %H:%M:%S'`" ***** For instance in $targetdir/$osusername/$dbname and mode=unsuspend, we will create a new custom virtual name $fqn.custom"

        export pathforcertifmaster="/home/admin/wwwroot/dolibarr_documents/sellyoursaas/crt"
        export pathforcertiflocal="/home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt"

		echo `date +'%Y-%m-%d %H:%M:%S'`" Check that SSL files for $fqn.custom exists to reuse them (CERTIFFORCUSTOMDOMAIN=$CERTIFFORCUSTOMDOMAIN)"

        if [[ "x$CERTIFFORCUSTOMDOMAIN" != "x" ]]; then
                # If a name for a custom CERTIF stored on master was forced, we use this one as SSL certificate
                export webCustomSSLCertificateCRT=$CERTIFFORCUSTOMDOMAIN.crt
                export webCustomSSLCertificateKEY=$CERTIFFORCUSTOMDOMAIN.key
                export webCustomSSLCertificateIntermediate=$CERTIFFORCUSTOMDOMAIN-intermediate.crt

                if [[ ! -e $pathforcertiflocal/$webCustomSSLCertificateCRT ]]; then
                        # If file or link does not exist
                        echo `date +'%Y-%m-%d %H:%M:%S'`" cp -pn file $pathforcertifmaster/$webCustomSSLCertificateCRT to $pathforcertiflocal/$webCustomSSLCertificateCRT"
                        cp -pn $pathforcertifmaster/$webCustomSSLCertificateCRT $pathforcertiflocal/$webCustomSSLCertificateCRT
                        # It is better to link to a bad certificate than linking to non existing file, so
                        if [[ ! -e $pathforcertiflocal/$webCustomSSLCertificateCRT ]]; then
                                echo "Previous cp not valid, so we create it from /etc/apache2/$webSSLCertificateCRT"
                                echo "ln -fs /etc/apache2/$webSSLCertificateCRT $pathforcertiflocal/$webCustomSSLCertificateCRT"
                                ln -fs /etc/apache2/$webSSLCertificateCRT $pathforcertiflocal/$webCustomSSLCertificateCRT
                        fi
                fi
                if [[ ! -e $pathforcertiflocal/$webCustomSSLCertificateKEY ]]; then
                        # If file or link does not exist
                        echo `date +'%Y-%m-%d %H:%M:%S'`" cp -pn file $pathforcertifmaster/$webCustomSSLCertificateKEY to $pathforcertiflocal/$webCustomSSLCertificateKEY"
                        cp -pn $pathforcertifmaster/$webCustomSSLCertificateKEY $pathforcertiflocal/$webCustomSSLCertificateKEY
                        # It is better to link to a bad certificate than linking to non existing file, so
                        if [[ ! -e $pathforcertiflocal/$webCustomSSLCertificateKEY ]]; then
                                echo "Previous cp not valid, so we create it from /etc/apache2/$webSSLCertificateKEY"
                                echo "ln -fs /etc/apache2/$webSSLCertificateKEY $pathforcertiflocal/$webCustomSSLCertificateKEY"
                                ln -fs /etc/apache2/$webSSLCertificateKEY $pathforcertiflocal/$webCustomSSLCertificateKEY
                        fi
                fi
                if [[ ! -e $pathforcertiflocal/$webCustomSSLCertificateIntermediate ]]; then
                        # If file or link does not exist
                        echo `date +'%Y-%m-%d %H:%M:%S'`" cp -pn file $pathforcertifmaster/$webCustomSSLCertificateIntermediate to $pathforcertiflocal/$webCustomSSLCertificateIntermediate"
                        cp -pn $pathforcertifmaster/$webCustomSSLCertificateIntermediate $pathforcertiflocal/$webCustomSSLCertificateIntermediate
                        # It is better to link to a bad certificate than linking to non existing file, so
                        if [[ ! -e $pathforcertiflocal/$webCustomSSLCertificateIntermediate ]]; then
                                echo "Previous cp not valid, so we recreate it from /etc/apache2/$webSSLCertificateIntermediate"
                                echo "ln -fs /etc/apache2/$webSSLCertificateIntermediate $pathforcertiflocal/$webCustomSSLCertificateIntermediate"
                                ln -fs /etc/apache2/$webSSLCertificateIntermediate $pathforcertiflocal/$webCustomSSLCertificateIntermediate
                        fi
                fi
        else
			# No $CERTIFFORCUSTOMDOMAIN forced (no cert file was created initially), so we will use existing one or generic one
            export domainnameorcustomurl=`echo $customurl | cut -d "." -f 1`

			# We must create the custom CRT file using letsencrypt if not yet created
			# Canceled: When we unsuspend, there is no need to generate the cert for the custom URL. Cert should already exists if a custom url has been defined.

			# If custom cert not found, we fallback on the wildcard one for server (will generate a warning, but it will works !)
			if [[ ! -e "/home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt/$fqn-custom.crt" ]]; then
				export pathforcertiflocal="/etc/apache2"
	            export webCustomSSLCertificateCRT=$webSSLCertificateCRT
    	        export webCustomSSLCertificateKEY=$webSSLCertificateKEY
        	    export webCustomSSLCertificateIntermediate=$webSSLCertificateIntermediate
            	export CERTIFFORCUSTOMDOMAIN="with.sellyoursaas.com"
			else
				export pathforcertiflocal="/home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt"
				export webCustomSSLCertificateCRT="$fqn-custom.crt"
				export webCustomSSLCertificateKEY="$fqn-custom.key"
				export webCustomSSLCertificateIntermediate="$fqn-custom-intermediate.crt"
				export CERTIFFORCUSTOMDOMAIN="$fqn-custom"
			fi
		fi


        # If the certificate file is not found, we disable SSL
        if [[ ! -e "$pathforcertiflocal/$webCustomSSLCertificateCRT" ]]; then
			SSLON="Off"
        else
			SSLON="On"
        fi

		export apacheconf="/etc/apache2/sellyoursaas-available/$fqn.custom.conf"
		echo "Create a new apache conf $apacheconf from $vhostfiletouse"

		if [[ -s $apacheconf ]]
		then
			echo "Apache conf $apacheconf already exists, we delete it since it may be a file from an old instance with same name"
			rm -f $apacheconf
		fi

		echo "cat $vhostfiletouse | sed -e 's/__webAppDomain__/$customurl/g' | \
				  sed -e 's/__webAppAliases__/$customurl/g' | \
				  sed -e 's/__webAppLogName__/$instancename/g' | \
                  sed -e 's;/etc/apache2/__webSSLCertificateCRT__;$pathforcertiflocal/$webCustomSSLCertificateCRT;g' | \
                  sed -e 's;/etc/apache2/__webSSLCertificateKEY__;$pathforcertiflocal/$webCustomSSLCertificateKEY;g' | \
                  sed -e 's;/etc/apache2/__webSSLCertificateIntermediate__;$pathforcertiflocal/$webCustomSSLCertificateIntermediate;g' | \
				  sed -e 's/__webAdminEmail__/$EMAILFROM/g' | \
				  sed -e 's/__osUsername__/$osusername/g' | \
				  sed -e 's/__osGroupname__/$osusername/g' | \
				  sed -e 's;__osUserPath__;$targetdir/$osusername/$dbname;g' | \
				  sed -e 's;__VirtualHostHead__;$VIRTUALHOSTHEAD;g' | \
				  sed -e 's;__AllowOverride__;$ALLOWOVERRIDE;g' | \
				  sed -e 's;__IncludeFromContract__;$INCLUDEFROMCONTRACT;g' | \
				  sed -e 's;__webMyAccount__;$SELLYOURSAAS_ACCOUNT_URL;g' | \
				  sed -e 's;__phpversion__;$phpversion;g' | \
				  sed -e 's;__fqn__;$fqn;g' | \
				  sed -e 's;__instancename__;$instancename;g' | \
				  sed -e 's;__localip__;$localip;g' | \
				  sed -e 's;__webAppPath__;$instancedir;g' | \
				  sed -e 's/with\.sellyoursaas\.com/$CERTIFFORCUSTOMDOMAIN/g' > $apacheconf"
		cat $vhostfiletouse | sed -e "s/__webAppDomain__/$customurl/g" | \
				  sed -e "s/__webAppAliases__/$customurl/g" | \
				  sed -e "s/__webAppLogName__/$instancename/g" | \
                  sed -e "s;/etc/apache2/__webSSLCertificateCRT__;$pathforcertiflocal/$webCustomSSLCertificateCRT;g" | \
                  sed -e "s;/etc/apache2/__webSSLCertificateKEY__;$pathforcertiflocal/$webCustomSSLCertificateKEY;g" | \
                  sed -e "s;/etc/apache2/__webSSLCertificateIntermediate__;$pathforcertiflocal/$webCustomSSLCertificateIntermediate;g" | \
				  sed -e "s/__webAdminEmail__/$EMAILFROM/g" | \
				  sed -e "s/__osUsername__/$osusername/g" | \
				  sed -e "s/__osGroupname__/$osusername/g" | \
				  sed -e "s;__osUserPath__;$targetdir/$osusername/$dbname;g" | \
				  sed -e "s;__VirtualHostHead__;$VIRTUALHOSTHEADFORSED;g" | \
				  sed -e "s;__AllowOverride__;$ALLOWOVERRIDE;g" | \
				  sed -e "s;__IncludeFromContract__;$INCLUDEFROMCONTRACT;g" | \
				  sed -e "s;__webMyAccount__;$SELLYOURSAAS_ACCOUNT_URL;g" | \
				  sed -e "s;__phpversion__;$phpversion;g" | \
				  sed -e "s;__fqn__;$fqn;g" | \
				  sed -e "s;__instancename__;$instancename;g" | \
				  sed -e "s;__localip__;$localip;g" | \
				  sed -e "s;__webAppPath__;$instancedir;g" | \
				  sed -e "s/with\.sellyoursaas\.com/$CERTIFFORCUSTOMDOMAIN/g" > $apacheconf


		#echo Enable conf with a2ensite $fqn.custom.conf
		#a2ensite $fqn.custom.conf
		echo Enable conf with ln -fs /etc/apache2/sellyoursaas-available/$fqn.custom.conf /etc/apache2/sellyoursaas-online
		ln -fs /etc/apache2/sellyoursaas-available/$fqn.custom.conf /etc/apache2/sellyoursaas-online

	fi


	# restore virtual host for public web sites by deleting links into sellyoursaas-enabled
	echo "Check if we have to enable virtual host for web sites"
	for fic in `ls /etc/apache2/sellyoursaas-available/$fqn.website-*.conf`
	do
		echo Enable conf with ln -fs /etc/apache2/sellyoursaas-available/$fqn.website-*.conf /etc/apache2/sellyoursaas-online
		ln -fs /etc/apache2/sellyoursaas-available/$fqn.website-*.conf /etc/apache2/sellyoursaas-online
	done


	echo /usr/sbin/apache2ctl configtest
	/usr/sbin/apache2ctl configtest
	if [[ "x$?" != "x0" ]]; then
		echo Error when running apache2ctl configtest
		echo "Failed to unsuspend instance $instancename.$domainname with: Error when running apache2ctl configtest" | mail -aFrom:$EMAILFROM -s "[Alert] Pb in suspend" $EMAILTO
		sleep 1
		exit 7
	fi

	echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Apache tasks finished. service apache2 reload"
	service apache2 reload
	if [[ "x$?" != "x0" ]]; then
		echo Error when running service apache2 reload
		echo "Failed to unsuspend instance $instancename.$domainname with: Error when running service apache2 reload" | mail -aFrom:$EMAILFROM -s "[Alert] Pb in suspend" $EMAILTO
		sleep 1
		exit 8
	#else
	#   A sleep is already don at end of script
	#	sleep 1
	fi

fi
}

deploy_customurl_vhost() {
# Create/Disable Apache virtual host
if [[ "$mode" == "deploycustomurl" ]]; then

	# Refuse to enable a vhost for a hostname already served by another enabled vhost (lock released at script exit)
	#exec 9>/run/lock/sellyoursaas-vhost.lock
	#flock -x 9
	#for hostnametocheck in $customurl; do
	#	for enabledconf in /etc/apache2/sellyoursaas-online/*.conf; do
	#		[[ -e "$enabledconf" && "$enabledconf" != "/etc/apache2/sellyoursaas-online/$fqn.custom.conf" ]] || continue
	#		if awk -v requested="${hostnametocheck,,}" 'tolower($1) == "servername" || tolower($1) == "serveralias" { for (i = 2; i <= NF; i++) { h = tolower($i); sub(/:[0-9]+$/, "", h); if (h == requested) found = 1 } } END { exit(found ? 0 : 1) }' "$enabledconf"; then
	#			echo "Error: hostname $hostnametocheck is already used by the enabled virtual host $enabledconf"
	#			exit 79
	#		fi
	#	done
	#done

	# Delete old custom conf file
	export apacheconf="/etc/apache2/sellyoursaas-available/$fqn.custom.conf"
	echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Create a new apache conf $apacheconf from $vhostfile"

	if [[ -s $apacheconf ]]
	then
		echo `date +'%Y-%m-%d %H:%M:%S'`" Apache conf $apacheconf already exists, we delete it since it may be a file from an old instance with same name"
		rm -f $apacheconf
	fi

	echo "cat $vhostfile | sed -e 's/__webAppDomain__/$customurl/g' | \
				  sed -e 's/__webAppAliases__/$customurl/g' | \
				  sed -e 's/__webAppLogName__/$instancename/g' | \
				  sed -e 's/__webSSLCertificateCRT__/$webSSLCustomCertificateCRT/g' | \
            	  sed -e 's/__webSSLCertificateKEY__/$webSSLCustomCertificateKEY/g' | \
            	  sed -e 's/__webSSLCertificateIntermediate__/$webSSLCustomCertificateIntermediate/g' | \
				  sed -e 's/__webAdminEmail__/$EMAILFROM/g' | \
				  sed -e 's/__osUsername__/$osusername/g' | \
				  sed -e 's/__osGroupname__/$osusername/g' | \
				  sed -e 's;__osUserPath__;$targetdir/$osusername/$dbname;g' | \
				  sed -e 's;__VirtualHostHead__;$VIRTUALHOSTHEAD;g' | \
				  sed -e 's;__AllowOverride__;$ALLOWOVERRIDE;g' | \
				  sed -e 's;__IncludeFromContract__;$INCLUDEFROMCONTRACT;g' | \
				  sed -e 's;__SELLYOURSAAS_LOGIN_FOR_SUPPORT__;$SELLYOURSAAS_LOGIN_FOR_SUPPORT;g' | \
				  sed -e 's;#ErrorLog;$ErrorLog;g' | \
				  sed -e 's;__webMyAccount__;$SELLYOURSAAS_ACCOUNT_URL;g' | \
				  sed -e 's;__webAppPath__;$instancedir;g' > $apacheconf"
		cat $vhostfile | sed -e "s/__webAppDomain__/$customurl/g" | \
				  sed -e "s/__webAppAliases__/$customurl/g" | \
				  sed -e "s/__webAppLogName__/$instancename/g" | \
				  sed -e "s/__webSSLCertificateCRT__/$webSSLCustomCertificateCRT/g" | \
            	  sed -e "s/__webSSLCertificateKEY__/$webSSLCustomCertificateKEY/g" | \
            	  sed -e "s/__webSSLCertificateIntermediate__/$webSSLCustomCertificateIntermediate/g" | \
				  sed -e "s/__webAdminEmail__/$EMAILFROM/g" | \
				  sed -e "s/__osUsername__/$osusername/g" | \
				  sed -e "s/__osGroupname__/$osusername/g" | \
				  sed -e "s;__osUserPath__;$targetdir/$osusername/$dbname;g" | \
				  sed -e "s;__VirtualHostHead__;$VIRTUALHOSTHEADFORSED;g" | \
				  sed -e "s;__AllowOverride__;$ALLOWOVERRIDE;g" | \
				  sed -e "s;__IncludeFromContract__;$INCLUDEFROMCONTRACT;g" | \
				  sed -e "s;__SELLYOURSAAS_LOGIN_FOR_SUPPORT__;$SELLYOURSAAS_LOGIN_FOR_SUPPORT;g" | \
				  sed -e "s;#ErrorLog;$ErrorLog;g" | \
				  sed -e "s;__webMyAccount__;$SELLYOURSAAS_ACCOUNT_URL;g" | \
				  sed -e "s;__webAppPath__;$instancedir;g" > $apacheconf
	export vhostko=$?
	echo `date +'%Y-%m-%d %H:%M:%S'`" Result of generation of file $apacheconf = $vhostko"

	echo Enable conf with ln -fs /etc/apache2/sellyoursaas-available/$fqn.custom.conf /etc/apache2/sellyoursaas-online
	ln -fs /etc/apache2/sellyoursaas-available/$fqn.custom.conf /etc/apache2/sellyoursaas-online

	echo `date +'%Y-%m-%d %H:%M:%S'`" Restart apache to have the new virtual host working"
	service apache2 reload
	if [[ "x$?" != "x0" ]]; then
		echo Error when running service apache2 reload
		echo "Failed to restart apache to validate the new virtual host $apacheconf: Error when running service apache2 reload" | mail -aFrom:$EMAILFROM -s "[Alert] Pb in apache reload to enable a new website" $EMAILTO
		sleep 1
		exit 20
	else
		sleep 3
	fi

	export customcrtfolder="/home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt"

	if [[ ! -d $customcrtfolder ]]; then
		echo "Create cert directory with mkdir $customcrtfolder; chown admin:admin $customcrtfolder;"
		mkdir $customcrtfolder; chown admin:admin $customcrtfolder;
	fi

	echo `date +'%Y-%m-%d %H:%M:%S'`" Generation of cert file for custom url"

	echo certbot certonly -n -v --webroot -w $instancedir/htdocs/ -d www.$customurl
	certbot certonly -n -v --webroot -w $instancedir/htdocs/ -d www.$customurl
	export certko=$?
	echo `date +'%Y-%m-%d %H:%M:%S'`" Result of generation of cert file for custom url = $certko"

	if [[ "x$?" != "x0" ]]; then
		echo Error when running certbot certonly --webroot -w $instancedir/htdocs/ -d www.$customurl
		echo "Failed to generate custom certificate www.$customurl for virtualhost $apacheconf: certbot certonly --webroot -w $instancedir/htdocs/ -d www.$customurl" | mail -aFrom:$EMAILFROM -s "[Alert] Pb in custom certificate generation" $EMAILTO
		sleep 1
		exit 20
	else
		sleep 3
	fi

	echo `date +'%Y-%m-%d %H:%M:%S'`" Link of generated cert file for custom url"
	echo "Link certificate for virtualhost with
		ln -fs /etc/letsencrypt/live/www.$customurl/privkey.pem /home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt/$instancename.$domainname-$customurl.key
		ln -fs /etc/letsencrypt/live/www.$customurl/cert.pem /home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt/$instancename.$domainname-$customurl.crt
		ln -fs /etc/letsencrypt/live/www.$customurl/fullchain.pem /home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt/$instancename.$domainname-$customurl-intermediate.crt
	"
	ln -fs /etc/letsencrypt/live/www.$customurl/privkey.pem /home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt/$instancename.$domainname-$customurl.key
	export certkeyko=$?
	ln -fs /etc/letsencrypt/live/www.$customurl/cert.pem /home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt/$instancename.$domainname-$customurl.crt
	export certcrtko=$?
	ln -fs /etc/letsencrypt/live/www.$customurl/fullchain.pem /home/admin/wwwroot/dolibarr_documents/sellyoursaas_local/crt/$instancename.$domainname-$customurl-intermediate.crt
	export certinterko=$?

	if [[ "x$certkeyko" != "x0" ]] || [[ "x$certcrtko" != "x0" ]] || [[ "x$certinterko" != "x0" ]]; then
		echo Error when linking certificate with error certkeyko=$certkeyko , certcrtko=$certcrtko and certinterko=$certinterko
		echo "Failed to linking certificate www.$customurl for virtualhost $apacheconf: certkeyko=$certkeyko , certcrtko=$certcrtko and certinterko=$certinterko" | mail -aFrom:$EMAILFROM -s "[Alert] Pb in custom certificate linking" $EMAILTO
		sleep 1
		exit 20
	else
		sleep 3
	fi


	echo `date +'%Y-%m-%d %H:%M:%S'`" Restart apache to have the new certificate being loaded"
	service apache2 reload
	if [[ "x$?" != "x0" ]]; then
		echo Error when running service apache2 reload
		echo "Failed to restart apache to validate the new virtual host $apacheconf: Error when running service apache2 reload" | mail -aFrom:$EMAILFROM -s "[Alert] Pb in apache reload to enable a new website" $EMAILTO
		sleep 1
		exit 20
	else
		sleep 3
	fi
fi
}

