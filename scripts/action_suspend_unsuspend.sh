#!/bin/bash

# To use this script with remote ssh (not required when using the remote agent):
# Create a symbolic link to this file .../action_suspend_unsuspend.sh into /usr/bin
# Grant adequate permissions (550 mean root and group www-data can read and execute, nobody can write)
# sudo chown root:www-data /usr/bin/action_suspend_unsuspend.sh
# sudo chmod 550 /usr/bin/action_suspend_unsuspend.sh
# And allow apache to sudo on this script by doing visudo to add line:
#www-data        ALL=(ALL) NOPASSWD: /usr/bin/action_suspend_unsuspend.sh


export now=`date +'%Y-%m-%d %H:%M:%S'`

echo
echo
echo "####################################### ${0} ${1}"
echo "${0} ${1} ... (other parameters not shown, they contain passwords)"
echo "# user id --------> $(id -u)"
echo "# now ------------> $now"
echo "# PID ------------> ${$}"
echo "# PWD ------------> $PWD"
#echo "# arguments ------> ${@}"
echo "# parent path ----> ${0%/*}"
echo "# realname name --> $(basename $(realpath ${0}))"
echo "# realname dir ---> $(dirname $(realpath ${0}))"

export PID=${$}
export ZONES_PATH="/etc/bind/zones"
export scriptdir=$(dirname $(realpath ${0}))

# possibility to change the directory of vhostfile templates
templatesdir=`grep '^templatesdir=' /etc/sellyoursaas.conf | cut -d '=' -f 2`
htdocsdir=`grep '^htdocsdir=' /etc/sellyoursaas.conf | cut -d '=' -f 2`
phpfpm=`grep '^phpfpm=' /etc/sellyoursaas.conf | cut -d '=' -f 2`
deploymentmode=$(grep '^deploymentmode=' /etc/sellyoursaas.conf | cut -d '=' -f 2)
if [[ -z "$deploymentmode" ]]; then
	deploymentmode="baremetal"
fi
if [[ ! "$deploymentmode" =~ ^[a-z][a-z0-9_]*$ ]]; then
	echo "Invalid deploymentmode '$deploymentmode' in /etc/sellyoursaas.conf" 1>&2
	exit 28
fi
deploylib="$scriptdir/lib/deploy_${deploymentmode}.sh"
if [[ ! -f "$deploylib" ]]; then
	echo "Unknown deploymentmode '$deploymentmode': library $deploylib not found" 1>&2
	exit 28
fi
# Used by the sourced deployment library (Apache/PHP-FPM templates).
phpversion=`grep '^phpversion=' /etc/sellyoursaas.conf | cut -d '=' -f 2`
export phpversion
# shellcheck source=scripts/lib/deploy_baremetal.sh
# shellcheck disable=SC1091
. "$deploylib"
localip=`grep '^localip=' /etc/sellyoursaas.conf | cut -d '=' -f 2`
# Not always set in /etc/sellyoursaas.conf: an empty value produces "<VirtualHost :443 :80>",
# which apache2ctl configtest refuses, so every vhost reload fails on that server.
if [[ "x$localip" == "x" ]]; then
	localip="*"
fi
if [[ "x$htdocsdir" == "x" ]]; then
	export htdocsdir="/htdocs"
fi
if [[ "$deploymentmode" == "docker" ]]; then
	if [[ "x$templatesdir" != "x" ]]; then
		export vhostfile="$templatesdir/vhostHttps-docker-sellyoursaas.template"
		export vhostfilesuspended="$templatesdir/vhostHttps-docker-sellyoursaas-suspended.template"
		export vhostfilemaintenance="$templatesdir/vhostHttps-docker-sellyoursaas-maintenance.template"
	else
		export vhostfile="$scriptdir/templates/vhostHttps-docker-sellyoursaas.template"
		export vhostfilesuspended="$scriptdir/templates/vhostHttps-docker-sellyoursaas-suspended.template"
		export vhostfilemaintenance="$scriptdir/templates/vhostHttps-docker-sellyoursaas-maintenance.template"
	fi
	export fpmpoolfiletemplate="$scriptdir/templates/osuxxx.template"
elif [[ "x$templatesdir" != "x" ]]; then
  if [[ "x$phpfpm" != "x" ]]; then
    export vhostfile="$templatesdir/vhostHttps-phpfpm-sellyoursaas.template"
    export vhostfilesuspended="$templatesdir/vhostHttps-phpfpm-sellyoursaas-suspended.template"
    export vhostfilemaintenance="$templatesdir/vhostHttps-phpfpm-sellyoursaas-maintenance.template"
    export fpmpoolfiletemplate="$templatesdir/phppool-phpfpm.template"
    export fpmservicefiletemplate="$templatesdir/poolservice-phpfpm.template"
  else
    export vhostfile="$templatesdir/vhostHttps-sellyoursaas.template"
    export vhostfilesuspended="$templatesdir/vhostHttps-sellyoursaas-suspended.template"
    export vhostfilemaintenance="$templatesdir/vhostHttps-sellyoursaas-maintenance.template"
    export fpmpoolfiletemplate="$templatesdir/osuxxx.template"
  fi
elif [[ "x$phpfpm" != "x" ]]; then
  export vhostfile="$scriptdir/templates/vhostHttps-phpfpm-sellyoursaas.template"
  export vhostfilesuspended="$scriptdir/templates/vhostHttps-phpfpm-sellyoursaas-suspended.template"
  export vhostfilemaintenance="$scriptdir/templates/vhostHttps-phpfpm-sellyoursaas-maintenance.template"
  export fpmpoolfiletemplate="$scriptdir/templates/phppool-phpfpm.template"
  export fpmservicefiletemplate="$scriptdir/templates/poolservice-phpfpm.template"
else
  export vhostfile="$scriptdir/templates/vhostHttps-sellyoursaas.template"
  export vhostfilesuspended="$scriptdir/templates/vhostHttps-sellyoursaas-suspended.template"
  export vhostfilemaintenance="$scriptdir/templates/vhostHttps-sellyoursaas-maintenance.template"
  export fpmpoolfiletemplate="$scriptdir/templates/osuxxx.template"
fi

if [ "$(id -u)" != "0" ]; then
	echo "This script must be run as root" 1>&2
	exit 100
fi

if [ "x$1" == "x" ]; then
	echo "Missing parameter 1 - mode (suspend|suspendmaintenance|unsuspend)" 1>&2
	exit 1
fi
if [ "x$2" == "x" ]; then
	echo "Missing parameter 2 - osusername" 1>&2
	exit 2
fi
if [ "x$3" == "x" ]; then
	echo "Missing parameter 3 - ospassword" 1>&2
	exit 3
fi
if [ "x$4" == "x" ]; then
	echo "Missing parameter 4 - instancename" 1>&2
	exit 4
fi
if [ "x$5" == "x" ]; then
	echo "Missing parameter 5 - domainname" 1>&2
	exit 5
fi
if [ "x$6" == "x" ]; then
	echo "Missing parameter 6 - dbname" 1>&2
	exit 6
fi
if [ "x$7" == "x" ]; then
	echo "Missing parameter 7 - dbport" 1>&2
	exit 7
fi
if [ "x${22}" == "x" ]; then
	echo "Missing parameter 22 - EMAILFROM" 1>&2
	exit 22
fi
if [ "x${23}" == "x" ]; then
	echo "Missing parameter 23 - REMOTEIP" 1>&2
	exit 23
fi


export mode=$1
export osusername=$2
export ospassword=$3
export instancename=$4
# domainname. Example: withX.mysaasdomain.com
export domainname=$5

export dbname=$6
export dbport=$7
export dbusername=$8
export dbpassword=$9

export fileforconfig1=${10}
export targetfileforconfig1=${11}
export dirwithdumpfile=${12}
export dirwithsources1=${13}
export targetdirwithsources1=${14}
export dirwithsources2=${15}
export targetdirwithsources2=${16}
export dirwithsources3=${17}
export targetdirwithsources3=${18}
export cronfile=${19}
export cliafter=${20}
export targetdir=${21}
export EMAILTO=${22}
export REMOTEIP=${23}
export SELLYOURSAAS_ACCOUNT_URL=${24}
export instancenameold=${25}
export domainnameold=${26}
export customurl=${27//£/ }
if [ "x$customurl" == "x-" ]; then
	customurl=""
fi
export contractlineid=${28}
export EMAILFROM=${29}
# CERTIFFORCUSTOMDOMAIN. Example: withY.mysaasdomain.com, myowndomain.com
export CERTIFFORCUSTOMDOMAIN=${30}
if [ "x$CERTIFFORCUSTOMDOMAIN" == "x-" ]; then
	CERTIFFORCUSTOMDOMAIN=""
fi
export archivedir=${31}
export SSLON=${32}
export apachereload=${33}
export ALLOWOVERRIDE=${34//£/ }
if [ "x$ALLOWOVERRIDE" == "x-" ]; then
	ALLOWOVERRIDE=""
fi
export VIRTUALHOSTHEAD=${35//£/ }
if [ "x$VIRTUALHOSTHEAD" == "x-" ]; then
	VIRTUALHOSTHEAD=""
fi
# Escape chars that have a special meaning in the replacement of a sed 's;;;' command, to avoid sed injection
export VIRTUALHOSTHEADFORSED=$(printf '%s' "$VIRTUALHOSTHEAD" | tr -d '\r\n' | sed -e 's/[\\;&]/\\&/g')
export ispaidinstance=${36}
export SELLYOURSAAS_LOGIN_FOR_SUPPORT=${37}
export directaccess=${38}
export sshaccesstype=${39}
export INCLUDEFROMCONTRACT=${40//£/ }
if [ "x$INCLUDEFROMCONTRACT" == "x-" ]; then
	INCLUDEFROMCONTRACT=""
fi

export CUSTOMDOMAIN=${46}



export ErrorLog='#ErrorLog'

export instancedir=$targetdir/$osusername/$dbname
export fqn=$instancename.$domainname
export fqnold=$instancenameold.$domainnameold
export CRONHEAD=${VIRTUALHOSTHEAD/php_value date.timezone /TZ=}

# set the generic ssl certificate name
export webSSLCertificateCRT=`grep '^websslcertificatecrt=' /etc/sellyoursaas.conf | cut -d '=' -f 2`
if [[ "x$webSSLCertificateCRT" == "x" ]]; then
	export webSSLCertificateCRT=with.sellyoursaas.com.crt
fi
export webSSLCertificateKEY=`grep '^websslcertificatekey=' /etc/sellyoursaas.conf | cut -d '=' -f 2`
if [[ "x$webSSLCertificateKEY" == "x" ]]; then
	export webSSLCertificateKEY=with.sellyoursaas.com.key
fi
export webSSLCertificateIntermediate=`grep '^websslcertificateintermediate=' /etc/sellyoursaas.conf | cut -d '=' -f 2`
if [[ "x$webSSLCertificateIntermediate" == "x" ]]; then
	export webSSLCertificateIntermediate=with.sellyoursaas.com-intermediate.crt
fi

# possibility to change the path of sellyoursass directory
olddoldataroot="/home/admin/wwwroot/dolibarr_documents"
newdoldataroot=`grep '^doldataroot=' /etc/sellyoursaas.conf | cut -d '=' -f 2`
if [[ "x$newdoldataroot" != "x" ]]; then
	fileforconfig1=${fileforconfig1/$olddoldataroot/$newdoldataroot}
	dirwithdumpfile=${dirwithdumpfile/$olddoldataroot/$newdoldataroot}
	dirwithsources1=${dirwithsources1/$olddoldataroot/$newdoldataroot}
	dirwithsources2=${dirwithsources2/$olddoldataroot/$newdoldataroot}
	dirwithsources3=${dirwithsources3/$olddoldataroot/$newdoldataroot}
	cronfile=${cronfile/$olddoldataroot/$newdoldataroot}
	cliafter=${cliafter/$olddoldataroot/$newdoldataroot}
fi

# For debug
echo `date +'%Y-%m-%d %H:%M:%S'`" input params for $0:"
echo "mode = $mode"
echo "osusername = $osusername"
echo "ospassword = XXXXXX"
echo "instancename = $instancename"
echo "domainname = $domainname"
echo "fileforconfig1 = $fileforconfig1"
echo "targetdir = $targetdir"
echo "EMAILTO = $EMAILTO"
echo "REMOTEIP = $REMOTEIP"
echo "SELLYOURSAAS_ACCOUNT_URL = $SELLYOURSAAS_ACCOUNT_URL"
echo "instancenameold = $instancenameold"
echo "domainnameold = $domainnameold"
echo "customurl = $customurl"
echo "contractlineid = $contractlineid"
echo "EMAILFROM = $EMAILFROM"
echo "CERTIFFORCUSTOMDOMAIN = $CERTIFFORCUSTOMDOMAIN"
echo "archivedir = $archivedir"
echo "SSLON = $SSLON"
echo "apachereload = $apachereload"
echo "ALLOWOVERRIDE = $ALLOWOVERRIDE"
echo "VIRTUALHOSTHEAD = $VIRTUALHOSTHEAD"
echo "ispaidinstance = $ispaidinstance"
echo "SELLYOURSAAS_LOGIN_FOR_SUPPORT = $SELLYOURSAAS_LOGIN_FOR_SUPPORT"
echo "directaccess = $directaccess"
echo "sshaccesstype = $sshaccesstype"
echo "ErrorLog = $ErrorLog"

echo `date +'%Y-%m-%d %H:%M:%S'`" calculated params:"
echo "instancedir = $instancedir"
echo "webSSLCertificateCRT = $webSSLCertificateCRT"
echo "webSSLCertificateKEY = $webSSLCertificateKEY"
echo "webSSLCertificateIntermediate = $webSSLCertificateIntermediate"
echo "fqn = $fqn"
echo "fqnold = $fqnold"
echo "CRONHEAD = $CRONHEAD"


testorconfirm="confirm"


deploy_ensure_cert_dir


# Rename

deploy_rename_vhost


# Suspend
# 'suspend' = change virtual host with a page with a message 'Suspended' and disable cron
# 'suspendmaintenance' = change virtual host with a page with a message 'Offline' and keep cron alive
# 'suspendredirect' = change virtual host with a page with a message 'Offline', will also update the DNS entry

deploy_suspend_vhost


# Unsuspend. Can also be used to force recreation of Virtual host.

deploy_unsuspend_vhost


# Cron

if [[ "$mode" == "unsuspend" ]]; then

	echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Reinstall cron file $cronfile"
	if [[ -f /var/spool/cron/crontabs/$osusername ]]; then
		echo merge existing $cronfile with existing /var/spool/cron/crontabs/$osusername
		# We remove the line that contains the dbname, TZ and comment into the tmp file
		echo "cat /var/spool/cron/crontabs/$osusername | grep -v $dbname | grep -v 'TZ=' | grep -v '^#' > /tmp/$dbname.tmp"
		cat /var/spool/cron/crontabs/$osusername | grep -v "$dbname" | grep -v "TZ=" | grep -v "^#" > /tmp/$dbname.tmp
		# Now we add the lines to use for this instance into the tmp file
		echo "cat $cronfile >> /tmp/$dbname.tmp"
		cat $cronfile >> /tmp/$dbname.tmp
		# Then we add an empty line (otherwise the last line is ignored)
		#echo "echo >> /tmp/$dbname.tmp"
		#echo >> /tmp/$dbname.tmp
		echo cp /tmp/$dbname.tmp /var/spool/cron/crontabs/$osusername
		cp /tmp/$dbname.tmp /var/spool/cron/crontabs/$osusername
		echo rm -f /tmp/$dbname.tmp
		rm -f /tmp/$dbname.tmp
	else
		echo cron file /var/spool/cron/crontabs/$osusername does not exists yet
		echo cp $cronfile /var/spool/cron/crontabs/$osusername
		cp $cronfile /var/spool/cron/crontabs/$osusername
	fi

	chown $osusername:$osusername /var/spool/cron/crontabs/$osusername
	chmod 600 /var/spool/cron/crontabs/$osusername
fi


if [[ "$mode" == "suspend" || "$mode" == "suspendredirect" ]]; then

	echo `date +'%Y-%m-%d %H:%M:%S'`" ***** Remove cron file /var/spool/cron/crontabs/$osusername"
	if [ -s /var/spool/cron/crontabs/$osusername ]; then
		mkdir -p /var/spool/cron/crontabs.disabled
		rm -f /var/spool/cron/crontabs.disabled/$osusername
		echo cp /var/spool/cron/crontabs/$osusername /var/spool/cron/crontabs.disabled/$osusername
		cp /var/spool/cron/crontabs/$osusername /var/spool/cron/crontabs.disabled/$osusername
		# We remove the line that contains the dbname
		echo "cat /var/spool/cron/crontabs/$osusername | grep -v $dbname > /tmp/$dbname.tmp"
		cat /var/spool/cron/crontabs/$osusername | grep -v $dbname > /tmp/$dbname.tmp
		# Copy the file without the dbname line
		echo cp /tmp/$dbname.tmp /var/spool/cron/crontabs/$osusername
		cp /tmp/$dbname.tmp /var/spool/cron/crontabs/$osusername
		echo rm -f /tmp/$dbname.tmp
		rm -f /tmp/$dbname.tmp
	else
		echo cron file /var/spool/cron/crontabs/$osusername already removed or empty
	fi

fi


if [[ "$mode" == "suspendredirect" ]]; then

	export ZONE="$domainname.hosts"

	echo `date +'%Y-%m-%d %H:%M:%S'`" ***** If IP for $instancename in DNS files /etc/bind/${ZONE} has changed and is not $REMOTEIP, we must also change the DNS entry."

	echo "Entry $instancename not found into host /etc/bind/${ZONE}, we must add it with: /home/admin/wwwroot/dolibarr/scripts/deployment_update_dnszone.php set ${ZONE} $instancename $REMOTEIP"

	/home/admin/wwwroot/dolibarr_sellyoursaas/scripts/deployment_update_dnszone.php set "$domainname" "$instancename" "$REMOTEIP"

	if [[ "$?x" != "0x" ]]; then
		echo error: Failed to update the DNS file.
		exit 15
	fi
fi


echo `date +'%Y-%m-%d %H:%M:%S'`" Process of action $mode of $instancename.$domainname for user $osusername finished"
sleep 1
echo `date +'%Y-%m-%d %H:%M:%S'`" return 0"
echo

exit 0
